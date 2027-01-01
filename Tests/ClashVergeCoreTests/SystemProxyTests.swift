import XCTest
@testable import ClashVergeCore

final class SystemProxyFakeRunner: CommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        let executable: String
        let arguments: [String]
        let administrator: Bool
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let handler: @Sendable (String, [String], Bool) throws -> CommandResult

    init(handler: @escaping @Sendable (String, [String], Bool) throws -> CommandResult) {
        self.handler = handler
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    private func record(_ call: Call) {
        lock.lock()
        recorded.append(call)
        lock.unlock()
    }

    func run(executable: String, arguments: [String], administrator: Bool) async throws -> CommandResult {
        record(Call(executable: executable, arguments: arguments, administrator: administrator))
        return try handler(executable, arguments, administrator)
    }
}

final class SystemProxyTests: XCTestCase {
    private let listAll = """
    An asterisk (*) denotes that a network service is disabled.
    *Thunderbolt Bridge
    Wi-Fi
    USB 10/100/1000 LAN
    """

    private let serviceOrder = """
    An asterisk (*) denotes that a network service is disabled.
    (1) Wi-Fi
    (Hardware Port: Wi-Fi, Device: en0)

    (2) USB 10/100/1000 LAN
    (Hardware Port: USB 10/100/1000 LAN, Device: en5)

    (*) Thunderbolt Bridge
    (Hardware Port: Thunderbolt Bridge, Device: bridge0)
    """

    private let routeOutput = """
       route to: default
    destination: default
           mask: default
        interface: en5
          flags: <UP,DONE,CLONE,STATIC,GLOBAL>
    """

    // MARK: Parsing / bypass

    func testBypassFormatting() {
        let defaults = ClashDefaults.defaultBypass.split(separator: ",").map(String.init)

        XCTAssertEqual(SystemProxyService.bypassList(useDefault: true, custom: ""), defaults)
        XCTAssertEqual(SystemProxyService.bypassList(useDefault: false, custom: ""), defaults)

        let customOnly = SystemProxyService.bypassList(useDefault: false, custom: "example.com, *.test.org\nfoo.bar")
        XCTAssertEqual(customOnly, ["example.com", "*.test.org", "foo.bar"])

        let combined = SystemProxyService.bypassList(useDefault: true, custom: "example.com, localhost, 127.0.0.1")
        XCTAssertTrue(combined.contains("example.com"))
        XCTAssertTrue(combined.contains("<local>"))
        XCTAssertEqual(combined.filter { $0.lowercased() == "localhost" }.count, 1)
        XCTAssertEqual(combined.filter { $0 == "127.0.0.1" }.count, 1)

        let string = SystemProxyService.bypassString(useDefault: true, custom: "example.com")
        XCTAssertTrue(string.contains("127.0.0.1"))
        XCTAssertTrue(string.contains("example.com"))
        XCTAssertTrue(string.contains(","))
        XCTAssertFalse(string.contains("\n"))
    }

    func testParseNetworkServicesAndPreference() {
        let services = SystemProxyService.parseNetworkServices(listAll)
        XCTAssertEqual(services, ["Wi-Fi", "USB 10/100/1000 LAN"])
        XCTAssertEqual(SystemProxyService.preferredService(from: services), "Wi-Fi")
        XCTAssertEqual(SystemProxyService.preferredService(from: ["USB 10/100/1000 LAN", "Ethernet"]), "Ethernet")
        XCTAssertEqual(SystemProxyService.preferredService(from: ["USB 10/100/1000 LAN", "Ethernet", "Wi-Fi"]), "Wi-Fi")
        XCTAssertEqual(SystemProxyService.preferredService(from: ["Thunderbolt Ethernet", "USB 10/100/1000 LAN"]), "Thunderbolt Ethernet")
        XCTAssertNil(SystemProxyService.preferredService(from: ["iPhone USB", "Thunderbolt Bridge"]))
        XCTAssertNil(SystemProxyService.preferredService(from: []))
    }

    func testParseServiceOrderAndRoute() {
        XCTAssertEqual(SystemProxyService.parseDefaultInterface(routeOutput), "en5")
        XCTAssertNil(SystemProxyService.parseDefaultInterface("no interface here"))

        let entries = SystemProxyService.parseServiceOrder(serviceOrder)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0], .init(service: "Wi-Fi", device: "en0", disabled: false))
        XCTAssertEqual(entries[1], .init(service: "USB 10/100/1000 LAN", device: "en5", disabled: false))
        XCTAssertEqual(entries[2], .init(service: "Thunderbolt Bridge", device: "bridge0", disabled: true))
        XCTAssertEqual(SystemProxyService.serviceName(forDevice: "en5", in: entries), "USB 10/100/1000 LAN")
        XCTAssertEqual(SystemProxyService.serviceName(forDevice: "EN0", in: entries), "Wi-Fi")
        XCTAssertNil(SystemProxyService.serviceName(forDevice: "en9", in: entries))
    }

    func testParseProxyOutput() {
        let enabled = SystemProxyService.parseProxyOutput("""
        Enabled: Yes
        Server: 127.0.0.1
        Port: 7897
        Authenticated Proxy Enabled: 0
        """)
        XCTAssertEqual(enabled, ParsedProxyEndpoint(enabled: true, host: "127.0.0.1", port: 7897))

        let disabled = SystemProxyService.parseProxyOutput("""
        Enabled: No
        Server: 
        Port: 0
        Authenticated Proxy Enabled: 0
        """)
        XCTAssertEqual(disabled, ParsedProxyEndpoint(enabled: false, host: "", port: 0))

        let ipv6 = SystemProxyService.parseProxyOutput("""
        Enabled: Yes
        Server: ::1
        Port: 7890
        """)
        XCTAssertEqual(ipv6.host, "::1")
        XCTAssertEqual(ipv6.port, 7890)
    }

    func testParseBypass() {
        XCTAssertEqual(
            SystemProxyService.parseBypass("localhost\n*.local\n192.168.0.0/16\n"),
            ["localhost", "*.local", "192.168.0.0/16"]
        )
        XCTAssertEqual(
            SystemProxyService.parseBypass("There aren't any bypass domains set on Wi-Fi.\n"),
            []
        )
    }

    // MARK: Service discovery

    func testPrimaryNetworkServicePrefersWiFi() async {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            return CommandResult(status: 1, stderr: "unexpected")
        }
        let service = SystemProxyService(runner: runner)
        let name = await service.primaryNetworkService()
        XCTAssertEqual(name, "Wi-Fi")
        // The default-route probe is attempted first; when it fails, Wi-Fi is preferred.
        XCTAssertEqual(runner.calls.map(\.arguments), [["-listallnetworkservices"], ["-n", "get", "default"]])
        XCTAssertEqual(runner.calls.first?.executable, "/usr/sbin/networksetup")
    }

    func testPrimaryNetworkServicePrefersActiveDefaultRouteOverWiFi() async {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\nUSB 10/100/1000 LAN\n")
            }
            if arguments == ["-n", "get", "default"] {
                return CommandResult(status: 0, stdout: self.routeOutput)
            }
            if arguments == ["-listnetworkserviceorder"] {
                return CommandResult(status: 0, stdout: self.serviceOrder)
            }
            return CommandResult(status: 1, stderr: "unexpected")
        }
        let service = SystemProxyService(runner: runner)
        let name = await service.primaryNetworkService()
        XCTAssertEqual(name, "USB 10/100/1000 LAN")
    }

    func testPrimaryNetworkServiceFallsBackToDefaultRoute() async {
        let runner = SystemProxyFakeRunner { executable, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(
                    status: 0,
                    stdout: "An asterisk (*) denotes that a network service is disabled.\n*Wi-Fi\niPhone USB\n"
                )
            }
            if arguments == ["-n", "get", "default"] {
                return CommandResult(status: 0, stdout: self.routeOutput)
            }
            if arguments == ["-listnetworkserviceorder"] {
                return CommandResult(status: 0, stdout: self.serviceOrder)
            }
            return CommandResult(status: 1, stderr: "unexpected \(executable) \(arguments)")
        }
        let service = SystemProxyService(runner: runner)
        let name = await service.primaryNetworkService()
        XCTAssertEqual(name, "USB 10/100/1000 LAN")
        XCTAssertTrue(runner.calls.contains { $0.arguments == ["-n", "get", "default"] })
        XCTAssertTrue(runner.calls.contains { $0.executable == "/sbin/route" })
    }

    func testPrimaryNetworkServiceLastResortUsesFirstEnabledService() async {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: "An asterisk (*) denotes that a network service is disabled.\nSurfshark\n")
            }
            if arguments == ["-n", "get", "default"] {
                return CommandResult(status: 0, stdout: "interface: utun6\n")
            }
            if arguments == ["-listnetworkserviceorder"] {
                return CommandResult(status: 0, stdout: self.serviceOrder)
            }
            return CommandResult(status: 1, stderr: "unexpected")
        }
        let service = SystemProxyService(runner: runner)
        let name = await service.primaryNetworkService()
        XCTAssertEqual(name, "Surfshark")
    }

    // MARK: Status

    func testStatusParsesWebProxyAndBypass() async {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            switch arguments {
            case ["-listallnetworkservices"]:
                return CommandResult(status: 0, stdout: self.listAll)
            case ["-getwebproxy", "Wi-Fi"]:
                return CommandResult(status: 0, stdout: "Enabled: Yes\nServer: 127.0.0.1\nPort: 7897\nAuthenticated Proxy Enabled: 0\n")
            case ["-getsecurewebproxy", "Wi-Fi"]:
                return CommandResult(status: 0, stdout: "Enabled: No\nServer: 127.0.0.1\nPort: 7897\nAuthenticated Proxy Enabled: 0\n")
            case ["-getproxybypassdomains", "Wi-Fi"]:
                return CommandResult(status: 0, stdout: "localhost\n*.local\n192.168.0.0/16\n")
            default:
                return CommandResult(status: 1, stderr: "unexpected")
            }
        }
        let service = SystemProxyService(runner: runner)
        let status = await service.status()
        XCTAssertEqual(
            status,
            SystemProxyStatus(
                enabled: true,
                host: "127.0.0.1",
                port: 7897,
                bypass: ["localhost", "*.local", "192.168.0.0/16"],
                networkService: "Wi-Fi"
            )
        )
    }

    func testStatusUsesSecureProxyWhenOnlySecureEnabled() async {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            switch arguments {
            case ["-listallnetworkservices"]:
                return CommandResult(status: 0, stdout: self.listAll)
            case ["-getwebproxy", "Wi-Fi"]:
                return CommandResult(status: 0, stdout: "Enabled: No\nServer: \nPort: 0\n")
            case ["-getsecurewebproxy", "Wi-Fi"]:
                return CommandResult(status: 0, stdout: "Enabled: Yes\nServer: 10.0.0.2\nPort: 8080\n")
            case ["-getproxybypassdomains", "Wi-Fi"]:
                return CommandResult(status: 0, stdout: "There aren't any bypass domains set on Wi-Fi.\n")
            default:
                return CommandResult(status: 1, stderr: "unexpected")
            }
        }
        let service = SystemProxyService(runner: runner)
        let status = await service.status()
        XCTAssertEqual(status, SystemProxyStatus(enabled: true, host: "10.0.0.2", port: 8080, bypass: [], networkService: "Wi-Fi"))
    }

    func testStatusWithoutServiceIsDisabled() async {
        let runner = SystemProxyFakeRunner { _, _, _ in
            CommandResult(status: 1, stderr: "no services")
        }
        let service = SystemProxyService(runner: runner)
        let status = await service.status()
        XCTAssertEqual(status, SystemProxyStatus(enabled: false, host: "", port: 0, bypass: [], networkService: nil))
    }

    // MARK: Enable / disable

    func testEnableCommandConstruction() async throws {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        try await service.enable(host: "127.0.0.1", port: 7897, bypass: ["localhost", "*.local"])

        let probeArgs: Set<[String]> = [["-listallnetworkservices"], ["-n", "get", "default"], ["-listnetworkserviceorder"]]
        let setterCalls = runner.calls.filter { !probeArgs.contains($0.arguments) }
        XCTAssertEqual(setterCalls.map(\.arguments), [
            ["-setwebproxy", "Wi-Fi", "127.0.0.1", "7897"],
            ["-setsecurewebproxy", "Wi-Fi", "127.0.0.1", "7897"],
            ["-setwebproxystate", "Wi-Fi", "on"],
            ["-setsecurewebproxystate", "Wi-Fi", "on"],
            ["-setsocksfirewallproxystate", "Wi-Fi", "off"],
            ["-setautoproxystate", "Wi-Fi", "off"],
            ["-setproxybypassdomains", "Wi-Fi", "localhost", "*.local"],
        ])
        XCTAssertTrue(setterCalls.allSatisfy { $0.executable == "/usr/sbin/networksetup" && !$0.administrator })
    }

    func testEnableWithEmptyBypassClearsBypass() async throws {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        try await service.enable(host: "127.0.0.1", port: 7897, bypass: [])
        XCTAssertTrue(runner.calls.contains { $0.arguments == ["-setproxybypassdomains", "Wi-Fi", "Empty"] })
    }

    func testEnableRejectsInvalidInput() async {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        do {
            try await service.enable(host: "", port: 7897, bypass: [])
            XCTFail("Expected empty host to throw")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        do {
            try await service.enable(host: "127.0.0.1", port: 0, bypass: [])
            XCTFail("Expected invalid port to throw")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    func testDisableCommandConstruction() async throws {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        try await service.disable()

        let probeArgs: Set<[String]> = [["-listallnetworkservices"], ["-n", "get", "default"], ["-listnetworkserviceorder"]]
        let setterCalls = runner.calls.filter { !probeArgs.contains($0.arguments) }
        XCTAssertEqual(setterCalls.map(\.arguments), [
            ["-setwebproxystate", "Wi-Fi", "off"],
            ["-setsecurewebproxystate", "Wi-Fi", "off"],
            ["-setsocksfirewallproxystate", "Wi-Fi", "off"],
            ["-setautoproxystate", "Wi-Fi", "off"],
            ["-setproxybypassdomains", "Wi-Fi", "Empty"],
        ])
    }

    func testSetEnabledDispatches() async throws {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        try await service.setEnabled(true, host: "127.0.0.1", port: 7897, bypass: ["localhost"])
        XCTAssertTrue(runner.calls.contains { $0.arguments.first == "-setwebproxy" })
        try await service.setEnabled(false, host: "127.0.0.1", port: 7897, bypass: ["localhost"])
        XCTAssertTrue(runner.calls.contains { $0.arguments == ["-setwebproxystate", "Wi-Fi", "off"] })
    }

    func testEnableWithoutNetworkServiceThrows() async {
        let runner = SystemProxyFakeRunner { _, _, _ in
            CommandResult(status: 1, stderr: "nope")
        }
        let service = SystemProxyService(runner: runner)
        do {
            try await service.enable(host: "127.0.0.1", port: 7897, bypass: [])
            XCTFail("Expected missing network service to throw")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        // disable is a no-op when there is nothing to disable
        do {
            try await service.disable()
        } catch {
            XCTFail("disable should not throw without a network service: \(error)")
        }
    }

    // MARK: Admin retry

    func testAdminRetryOnPermissionError() async throws {
        let runner = SystemProxyFakeRunner { _, arguments, administrator in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            if arguments.first == "-setwebproxy", !administrator {
                return CommandResult(status: 1, stderr: "** Error: Command requires admin privileges.")
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        try await service.enable(host: "127.0.0.1", port: 7897, bypass: ["localhost"])

        let webProxyCalls = runner.calls.filter { $0.arguments.first == "-setwebproxy" }
        XCTAssertEqual(webProxyCalls.count, 2)
        XCTAssertEqual(webProxyCalls[0].administrator, false)
        XCTAssertEqual(webProxyCalls[1].administrator, true)
        XCTAssertEqual(webProxyCalls[1].arguments, ["-setwebproxy", "Wi-Fi", "127.0.0.1", "7897"])
    }

    func testAdminRetryFailureThrows() async {
        let runner = SystemProxyFakeRunner { _, arguments, administrator in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            if arguments.first == "-setwebproxy" {
                if !administrator {
                    return CommandResult(status: 1, stderr: "** Error: Command requires admin privileges.")
                }
                return CommandResult(status: 1, stderr: "** Error: User canceled.")
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        do {
            try await service.enable(host: "127.0.0.1", port: 7897, bypass: [])
            XCTFail("Expected admin retry failure to throw")
        } catch let error as AppError {
            XCTAssertTrue(error.message.contains("User canceled"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let webProxyCalls = runner.calls.filter { $0.arguments.first == "-setwebproxy" }
        XCTAssertEqual(webProxyCalls.map(\.administrator), [false, true])
    }

    func testNonPermissionFailureDoesNotRetryAsAdmin() async {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            if arguments.first == "-setwebproxystate" {
                return CommandResult(status: 1, stderr: "** Error: Wi-Fi is not a recognized network service.")
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        do {
            try await service.enable(host: "127.0.0.1", port: 7897, bypass: [])
            XCTFail("Expected failure to throw")
        } catch let error as AppError {
            XCTAssertTrue(error.message.contains("not a recognized network service"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let adminCalls = runner.calls.filter(\.administrator)
        XCTAssertTrue(adminCalls.isEmpty)
    }

    func testRequiresAdministratorHeuristic() {
        XCTAssertTrue(SystemProxyService.requiresAdministrator(CommandResult(status: 1, stderr: "Command requires admin privileges.")))
        XCTAssertTrue(SystemProxyService.requiresAdministrator(CommandResult(status: 1, stderr: "Operation not permitted")))
        XCTAssertTrue(SystemProxyService.requiresAdministrator(CommandResult(status: 1, stdout: "You must be root to do this")))
        XCTAssertFalse(SystemProxyService.requiresAdministrator(CommandResult(status: 0, stderr: "admin")))
        XCTAssertFalse(SystemProxyService.requiresAdministrator(CommandResult(status: 1, stderr: "Network service not found")))
    }

    func testErrorMessageFallsBackToStdout() {
        let message = SystemProxyService.errorMessage(
            arguments: ["-setwebproxy", "Wi-Fi"],
            result: CommandResult(status: 2, stdout: "boom", stderr: "")
        )
        XCTAssertTrue(message.contains("-setwebproxy"))
        XCTAssertTrue(message.contains("boom"))
        XCTAssertTrue(message.contains("2"))
    }

    // MARK: PAC

    func testPACCommands() async throws {
        let runner = SystemProxyFakeRunner { _, arguments, _ in
            if arguments == ["-listallnetworkservices"] {
                return CommandResult(status: 0, stdout: self.listAll)
            }
            if arguments == ["-getautoproxyurl", "Wi-Fi"] {
                return CommandResult(status: 0, stdout: "URL: http://127.0.0.1:7897/pac\nEnabled: Yes\n")
            }
            return CommandResult(status: 0)
        }
        let service = SystemProxyService(runner: runner)
        try await service.enablePAC(url: "http://127.0.0.1:7897/pac")
        let probeArgs: Set<[String]> = [["-listallnetworkservices"], ["-n", "get", "default"], ["-listnetworkserviceorder"]]
        let pacCalls = runner.calls.filter { !probeArgs.contains($0.arguments) }
        XCTAssertEqual(pacCalls.map(\.arguments), [
            ["-setautoproxyurl", "Wi-Fi", "http://127.0.0.1:7897/pac"],
            ["-setautoproxystate", "Wi-Fi", "on"],
            ["-setwebproxystate", "Wi-Fi", "off"],
            ["-setsecurewebproxystate", "Wi-Fi", "off"],
            ["-setsocksfirewallproxystate", "Wi-Fi", "off"],
        ])

        try await service.disablePAC()
        XCTAssertTrue(runner.calls.contains { $0.arguments == ["-setautoproxystate", "Wi-Fi", "off"] })

        let status = await service.pacStatus()
        XCTAssertEqual(status?.enabled, true)
        XCTAssertEqual(status?.url, "http://127.0.0.1:7897/pac")
    }

    // MARK: Process runner

    func testShellQuotingAndAppleScriptEscaping() {
        XCTAssertEqual(ProcessCommandRunner.shellQuote("plain"), "'plain'")
        XCTAssertEqual(ProcessCommandRunner.shellQuote("Wi-Fi"), "'Wi-Fi'")
        XCTAssertEqual(ProcessCommandRunner.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(ProcessCommandRunner.shellQuote(""), "''")

        let command = ProcessCommandRunner.shellCommand(
            executable: "/usr/sbin/networksetup",
            arguments: ["-setwebproxy", "Wi-Fi", "127.0.0.1", "7897"]
        )
        XCTAssertEqual(command, "'/usr/sbin/networksetup' '-setwebproxy' 'Wi-Fi' '127.0.0.1' '7897'")

        let script = ProcessCommandRunner.appleScriptString("echo \"hi\" \\ there")
        XCTAssertEqual(script, "\"echo \\\"hi\\\" \\\\ there\"")
    }

    func testProcessCommandRunnerRunsDirectCommand() async throws {
        let runner = ProcessCommandRunner()
        let result = try await runner.run(executable: "/bin/echo", arguments: ["hello world"], administrator: false)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "hello world")
        XCTAssertEqual(result.stderr, "")
    }

    func testProcessCommandRunnerFailureStatus() async throws {
        let runner = ProcessCommandRunner()
        let result = try await runner.run(executable: "/usr/bin/false", arguments: [], administrator: false)
        XCTAssertNotEqual(result.status, 0)
    }
}
