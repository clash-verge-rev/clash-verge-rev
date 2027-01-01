import Foundation
import XCTest
@testable import ClashVergeCore

final class ConfigRendererTests: XCTestCase {
    private func parseYAML(_ text: String) throws -> YAMLValue {
        try YAMLValue.parse(text)
    }

    private func baseProfile() throws -> YAMLValue {
        try parseYAML("""
        mixed-port: 9999
        socks-port: 7891
        port: 7890
        redir-port: 7892
        tproxy-port: 7893
        mode: rule
        log-level: debug
        allow-lan: false
        ipv6: true
        external-controller: 0.0.0.0:9090
        secret: profile-secret
        proxies:
          - name: p1
            type: ss
            server: 1.1.1.1
            port: 443
            cipher: aes-128-gcm
            password: x
          - name: p2
            type: ss
            server: 2.2.2.2
            port: 443
            cipher: aes-128-gcm
            password: x
          - name: p3
            type: ss
            server: 3.3.3.3
            port: 443
            cipher: aes-128-gcm
            password: x
        proxy-groups:
          - name: G1
            type: select
            proxies: [p1, p2, DIRECT]
          - name: G2
            type: url-test
            proxies: [p1, p3]
        rules:
          - MATCH,DIRECT
        dns:
          enable: true
          enhanced-mode: fake-ip
          nameserver: [9.9.9.9]
          nameserver-policy:
            old.example: 8.8.8.8
          fallback-filter:
            geoip: true
            domain: [old.example]
        hosts:
          old.example: 192.0.2.1
        tun:
          mtu: 1400
          stack: gvisor
        """)
    }

    // MARK: Defaults and ports

    func testDefaultsPortsClashMergeAndYAMLOutput() throws {
        let clash = ClashConfig.template()
        let input = RuntimeRenderInput(
            profileConfig: try baseProfile(),
            profileName: "Test Profile",
            clashConfig: clash,
            verge: VergeConfig()
        )
        let rendered = try ConfigRenderer.render(input)
        let config = try XCTUnwrap(rendered.config.objectValue)
        XCTAssertEqual(config["mixed-port"]?.intValue, 7897)
        XCTAssertNil(config["socks-port"])
        XCTAssertNil(config["port"])
        XCTAssertNil(config["redir-port"])
        XCTAssertNil(config["tproxy-port"])
        XCTAssertEqual(config["external-controller"]?.stringValue, "")
        XCTAssertEqual(config["secret"]?.stringValue, clash.secret)
        XCTAssertEqual(config["mode"]?.stringValue, "rule")
        XCTAssertEqual(config["log-level"]?.stringValue, "info")
        XCTAssertEqual(config["allow-lan"]?.boolValue, false)
        XCTAssertEqual(config["ipv6"]?.boolValue, true)
        XCTAssertEqual(config["tun"]?.objectValue?["enable"]?.boolValue, false)
        XCTAssertEqual(config["tun"]?.objectValue?["stack"]?.stringValue, "system")
        XCTAssertEqual(config["tun"]?.objectValue?["mtu"]?.intValue, 1400)
        XCTAssertEqual(config["dns"]?.objectValue?["enable"]?.boolValue, true)
        XCTAssertEqual(config["dns"]?.objectValue?["enhanced-mode"]?.stringValue, "fake-ip")

        let reparsed = try YAMLValue.parse(rendered.yaml)
        XCTAssertEqual(reparsed, rendered.config)
        XCTAssertTrue(rendered.yaml.contains("proxies:"))

        var verge = VergeConfig()
        verge.vergeSocksEnabled = true
        verge.vergeHttpEnabled = true
        verge.vergeRedirEnabled = true
        verge.enableExternalController = true
        var modifiedClash = clash
        modifiedClash.mapping["socks-port"] = .int(7898)
        modifiedClash.mapping["port"] = .int(7899)
        modifiedClash.mapping["redir-port"] = .int(7895)
        let enabledInput = RuntimeRenderInput(
            profileConfig: try baseProfile(),
            profileName: "Test Profile",
            clashConfig: modifiedClash,
            verge: verge
        )
        let enabledRendered = try ConfigRenderer.render(enabledInput)
        let enabled = try XCTUnwrap(enabledRendered.config.objectValue)
        XCTAssertEqual(enabled["socks-port"]?.intValue, 7898)
        XCTAssertEqual(enabled["port"]?.intValue, 7899)
        XCTAssertEqual(enabled["redir-port"]?.intValue, 7895)
        XCTAssertEqual(enabled["external-controller"]?.stringValue, modifiedClash.externalController)

        // Disabled listeners are removed even when the app config does not mention them.
        let sparseClash = ClashConfig(mapping: ["mixed-port": .int(7897), "mode": .string("rule")])
        let sparseRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try baseProfile(),
            profileName: "Sparse",
            clashConfig: sparseClash,
            verge: VergeConfig()
        ))
        let sparse = try XCTUnwrap(sparseRendered.config.objectValue)
        XCTAssertNil(sparse["socks-port"])
        XCTAssertNil(sparse["port"])
        XCTAssertNil(sparse["redir-port"])
        XCTAssertNil(sparse["tproxy-port"])
    }

    // MARK: TUN and DNS defaults

    func testTunEnableFakeIPDNSAndNativeDefault() throws {
        var verge = VergeConfig()
        verge.enableTunMode = true
        let profile = try parseYAML("proxies: []\nipv6: true\ndns:\n  enhanced-mode: fake-ip\n")
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: profile,
            profileName: "Tun",
            clashConfig: ClashConfig.template(),
            verge: verge
        ))
        let config = try XCTUnwrap(rendered.config.objectValue)
        let dns = try XCTUnwrap(config["dns"]?.objectValue)
        XCTAssertEqual(dns["enable"]?.boolValue, true)
        XCTAssertEqual(dns["ipv6"]?.boolValue, true)
        XCTAssertEqual(dns["enhanced-mode"]?.stringValue, "fake-ip")
        XCTAssertEqual(dns["fake-ip-range"]?.stringValue, "198.18.0.1/16")
        XCTAssertEqual(dns["fake-ip-range6"]?.stringValue, "2001:2::0/64")
        let tun = try XCTUnwrap(config["tun"]?.objectValue)
        XCTAssertEqual(tun["enable"]?.boolValue, true)
        XCTAssertEqual(tun["mtu"]?.intValue, 1500)
        XCTAssertEqual(tun["dns-mode"]?.stringValue, "native")

        // IPv6 disabled: no fake-ip-range6.
        let noIPv6 = try parseYAML("proxies: []\n")
        var ipv4Clash = ClashConfig.template()
        ipv4Clash.mapping["ipv6"] = .bool(false)
        let noIPv6Rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: noIPv6,
            profileName: "Tun",
            clashConfig: ipv4Clash,
            verge: verge
        ))
        let noIPv6Config = try XCTUnwrap(noIPv6Rendered.config.objectValue)
        XCTAssertEqual(noIPv6Config["dns"]?.objectValue?["enable"]?.boolValue, true)
        XCTAssertEqual(noIPv6Config["dns"]?.objectValue?["ipv6"]?.boolValue, false)
        XCTAssertEqual(noIPv6Config["dns"]?.objectValue?["enhanced-mode"]?.stringValue, "fake-ip")
        XCTAssertEqual(noIPv6Config["dns"]?.objectValue?["fake-ip-range"]?.stringValue, "198.18.0.1/16")
        XCTAssertNil(noIPv6Config["dns"]?.objectValue?["fake-ip-range6"])

        // Deliberate redir-host setup is left alone.
        let redirHost = try parseYAML("dns:\n  enable: false\n  enhanced-mode: redir-host\n")
        let redirRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: redirHost,
            profileName: "Tun",
            clashConfig: ClashConfig.template(),
            verge: verge
        ))
        let redirConfig = try XCTUnwrap(redirRendered.config.objectValue)
        let redirDNS = try XCTUnwrap(redirConfig["dns"]?.objectValue)
        XCTAssertEqual(redirDNS["enable"]?.boolValue, false)
        XCTAssertEqual(redirDNS["enhanced-mode"]?.stringValue, "redir-host")
        XCTAssertNil(redirDNS["fake-ip-range"])
        XCTAssertNil(redirDNS["fake-ip-range6"])
        XCTAssertNil(redirConfig["tun"]?.objectValue?["dns-mode"])
        XCTAssertEqual(redirConfig["tun"]?.objectValue?["mtu"]?.intValue, 1500)

        // TUN off leaves DNS untouched.
        let dnsDisabled = try parseYAML("dns:\n  enable: false\n")
        let offRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: dnsDisabled,
            profileName: "NoTun",
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        let offConfig = try XCTUnwrap(offRendered.config.objectValue)
        XCTAssertEqual(offConfig["dns"]?.objectValue?["enable"]?.boolValue, false)
        XCTAssertNil(offConfig["tun"]?.objectValue?["dns-mode"])
        XCTAssertEqual(offConfig["tun"]?.objectValue?["enable"]?.boolValue, false)
        XCTAssertEqual(offConfig["tun"]?.objectValue?["mtu"]?.intValue, 1500)

        // Existing dns-mode wins; blank dns-mode becomes native.
        func dnsMode(clashDnsMode: YAMLValue?, dnsEnabled: Bool = true) throws -> String? {
            var clash = ClashConfig.template()
            var tunMap: [String: YAMLValue] = ["enable": .bool(false), "stack": .string("system")]
            if let clashDnsMode { tunMap["dns-mode"] = clashDnsMode }
            clash.mapping["tun"] = .object(tunMap)
            let dnsText = dnsEnabled
                ? "dns: {enable: true, enhanced-mode: fake-ip}\n"
                : "dns: {enable: false, enhanced-mode: redir-host}\n"
            let rendered = try ConfigRenderer.render(RuntimeRenderInput(
                profileConfig: try parseYAML(dnsText),
                profileName: "DNS Mode",
                clashConfig: clash,
                verge: verge
            ))
            return rendered.config.objectValue?["tun"]?.objectValue?["dns-mode"]?.stringValue
        }
        XCTAssertEqual(try dnsMode(clashDnsMode: nil), "native")
        XCTAssertEqual(try dnsMode(clashDnsMode: .string("")), "native")
        XCTAssertEqual(try dnsMode(clashDnsMode: .string("disabled")), "disabled")
        XCTAssertNil(try dnsMode(clashDnsMode: nil, dnsEnabled: false))

        // A non-authoritative dns-mode written by a merge survives.
        var noModeClash = ClashConfig.template()
        noModeClash.mapping["tun"] = .object(["enable": .bool(false), "stack": .string("system")])
        let hijacked = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("dns: {enable: true, enhanced-mode: fake-ip}\n"),
            profileName: "DNS Mode",
            profileMerge: try parseYAML("tun: {dns-mode: hijack}"),
            clashConfig: noModeClash,
            verge: verge
        ))
        XCTAssertEqual(hijacked.config.objectValue?["tun"]?.objectValue?["dns-mode"]?.stringValue, "hijack")

        // Existing tun keys survive enabling.
        let existingTun = try parseYAML("tun:\n  stack: gvisor\n  auto-route: false\n")
        let minimalClash = ClashConfig(mapping: ["tun": .object(["enable": .bool(false)])])
        let existingRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: existingTun,
            profileName: "Tun Keys",
            clashConfig: minimalClash,
            verge: verge
        ))
        let existingConfig = try XCTUnwrap(existingRendered.config.objectValue)
        XCTAssertEqual(existingConfig["tun"]?.objectValue?["stack"]?.stringValue, "gvisor")
        XCTAssertEqual(existingConfig["tun"]?.objectValue?["auto-route"]?.boolValue, false)
        XCTAssertEqual(existingConfig["tun"]?.objectValue?["enable"]?.boolValue, true)
        XCTAssertEqual(existingConfig["tun"]?.objectValue?["mtu"]?.intValue, 1500)
    }

    // MARK: Builtin enhance

    func testBuiltinEnhancedHysteriaAlpnAndLowercaseKeys() throws {
        let profile = try parseYAML("""
        MiXeD-Key: 1
        proxies:
          - name: hy
            type: hysteria
            server: h.example.com
            port: 443
            alpn: h3
          - name: other
            type: vless
            server: v.example.com
            port: 443
            uuid: u
            alpn: h2
        """)
        var verge = VergeConfig()
        verge.enableBuiltinEnhanced = true
        let enabled = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: profile,
            profileName: "HY",
            clashConfig: ClashConfig.template(),
            verge: verge
        ))
        let enabledConfig = try XCTUnwrap(enabled.config.objectValue)
        XCTAssertEqual(enabledConfig["mixed-key"]?.intValue, 1)
        XCTAssertNil(enabledConfig["MiXeD-Key"])
        let proxies = try XCTUnwrap(enabledConfig["proxies"]?.arrayValue)
        XCTAssertEqual(proxies[0].objectValue?["alpn"]?.arrayValue?.compactMap(\.stringValue), ["h3"])
        XCTAssertEqual(proxies[1].objectValue?["alpn"]?.stringValue, "h2")

        verge.enableBuiltinEnhanced = false
        let disabled = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: profile,
            profileName: "HY",
            clashConfig: ClashConfig.template(),
            verge: verge
        ))
        let disabledConfig = try XCTUnwrap(disabled.config.objectValue)
        XCTAssertEqual(disabledConfig["mixed-key"]?.intValue, 1)
        XCTAssertEqual(disabledConfig["proxies"]?.arrayValue?[0].objectValue?["alpn"]?.stringValue, "h3")
    }

    // MARK: Sequence overrides

    func testSequenceOverrides() throws {
        let rulesOverride = try parseYAML("""
        prepend:
          - DOMAIN,pre.example,DIRECT
        append:
          - MATCH,DIRECT
        delete:
          - MATCH,DIRECT
        """)
        let proxiesOverride = try parseYAML("""
        prepend:
          - name: newpre
            type: ss
            server: 4.4.4.4
            port: 443
            cipher: aes-128-gcm
            password: x
        append:
          - name: p4
            type: ss
            server: 5.5.5.5
            port: 443
            cipher: aes-128-gcm
            password: x
        delete: [p1]
        """)
        let groupsOverride = try parseYAML("""
        prepend:
          - name: G0
            type: select
            proxies: [p1, DIRECT]
        delete: [G2]
        """)
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try baseProfile(),
            profileName: "Seq",
            rulesOverride: rulesOverride,
            proxiesOverride: proxiesOverride,
            groupsOverride: groupsOverride,
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        let config = try XCTUnwrap(rendered.config.objectValue)
        let proxyNames = config["proxies"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue }
        XCTAssertEqual(proxyNames, ["newpre", "p2", "p3", "p4"])
        let groups = try XCTUnwrap(config["proxy-groups"]?.arrayValue)
        XCTAssertEqual(groups.compactMap { $0.objectValue?["name"]?.stringValue }, ["G0", "G1"])
        let g1 = try XCTUnwrap(groups[1].objectValue)
        XCTAssertEqual(g1["proxies"]?.arrayValue?.compactMap(\.stringValue), ["newpre", "p4", "p2", "DIRECT"])
        let g0 = try XCTUnwrap(groups[0].objectValue)
        XCTAssertEqual(g0["proxies"]?.arrayValue?.compactMap(\.stringValue), ["DIRECT"])
        let rules = config["rules"]?.arrayValue?.compactMap(\.stringValue)
        XCTAssertEqual(rules, ["DOMAIN,pre.example,DIRECT", "MATCH,DIRECT"])

        // Added proxies go into the first select/selector group, not a url-test group.
        let orderedProfile = try parseYAML("""
        proxies:
          - {name: p1, type: ss, server: 1.1.1.1, port: 443, cipher: aes-128-gcm, password: x}
        proxy-groups:
          - name: auto
            type: url-test
            proxies: [p1]
          - name: selector
            type: selector
            proxies: [p1, DIRECT]
          - name: second
            type: select
            proxies: [p1]
        """)
        let added = try parseYAML("append:\n  - {name: p2, type: ss, server: 2.2.2.2, port: 443, cipher: aes-128-gcm, password: x}\n")
        let orderedRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: orderedProfile,
            profileName: "Order",
            proxiesOverride: added,
            clashConfig: ClashConfig(mapping: [:]),
            verge: VergeConfig()
        ))
        let orderedGroups = try XCTUnwrap(orderedRendered.config.objectValue?["proxy-groups"]?.arrayValue)
        XCTAssertEqual(orderedGroups[0].objectValue?["proxies"]?.arrayValue?.compactMap(\.stringValue), ["p1"])
        XCTAssertEqual(orderedGroups[1].objectValue?["proxies"]?.arrayValue?.compactMap(\.stringValue), ["p2", "p1", "DIRECT"])
        XCTAssertEqual(orderedGroups[2].objectValue?["proxies"]?.arrayValue?.compactMap(\.stringValue), ["p1"])

        // Non-sequence proxy-groups value is preserved when only proxies are overridden.
        let invalidGroupsProfile = try parseYAML("""
        proxies:
          - {name: proxy1, type: ss, server: 1.1.1.1, port: 443, cipher: aes-128-gcm, password: x}
        proxy-groups: invalid
        """)
        let deleteOverride = try parseYAML("delete: [proxy1]\n")
        let invalidRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: invalidGroupsProfile,
            profileName: "Invalid",
            proxiesOverride: deleteOverride,
            clashConfig: ClashConfig(mapping: [:]),
            verge: VergeConfig()
        ))
        XCTAssertEqual(invalidRendered.config["proxy-groups"]?.stringValue, "invalid")
        XCTAssertEqual(invalidRendered.config["proxies"]?.arrayValue?.count, 0)
    }

    func testParseSequenceOverride() throws {
        XCTAssertNil(ConfigRenderer.parseSequenceOverride(nil))
        XCTAssertNil(ConfigRenderer.parseSequenceOverride(.null))
        XCTAssertNil(ConfigRenderer.parseSequenceOverride(.string("not a mapping")))
        let empty = ConfigRenderer.parseSequenceOverride(.object([:]))
        XCTAssertEqual(empty, SequenceOverride())
        let override = ConfigRenderer.parseSequenceOverride(try parseYAML("""
        prepend: [a, b]
        append: [c]
        delete: [d, 5]
        """))
        let unwrapped = try XCTUnwrap(override)
        XCTAssertEqual(unwrapped.prepend, [.string("a"), .string("b")])
        XCTAssertEqual(unwrapped.append, [.string("c")])
        XCTAssertEqual(unwrapped.delete, ["d", "5"])
    }

    // MARK: Merge and ordering

    func testMergeDeepAndShallowRulesAndOrdering() throws {
        let profile = try parseYAML("""
        mode: rule
        dns:
          enable: true
          nameserver: [9.9.9.9]
          nameserver-policy:
            old.example: 8.8.8.8
          fallback-filter:
            geoip: true
            domain: [old.example]
        hosts:
          old.example: 192.0.2.1
        tun:
          mtu: 1400
        extra:
          nested:
            b: 2
        """)
        let merge = try parseYAML("""
        MODE: global
        dns:
          nameserver-policy:
            new.example: 1.1.1.1
          fallback-filter:
            geoip: false
        hosts:
          new.example: 192.0.2.2
        tun:
          enable: true
          stack: system
        extra:
          nested:
            a: 1
        new-top: added
        """)
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: profile,
            profileName: "Merge",
            profileMerge: merge,
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        let config = try XCTUnwrap(rendered.config.objectValue)
        XCTAssertEqual(config["mode"]?.stringValue, "rule")
        XCTAssertTrue(rendered.discardedKeys.contains("mode"))
        XCTAssertTrue(rendered.discardedKeys.contains("tun.enable"))
        let dns = try XCTUnwrap(config["dns"]?.objectValue)
        XCTAssertEqual(dns["nameserver"]?.arrayValue?.compactMap(\.stringValue), ["9.9.9.9"])
        XCTAssertEqual(dns["nameserver-policy"]?.objectValue?["new.example"]?.stringValue, "1.1.1.1")
        XCTAssertNil(dns["nameserver-policy"]?.objectValue?["old.example"])
        XCTAssertEqual(dns["fallback-filter"]?.objectValue?["geoip"]?.boolValue, false)
        XCTAssertNil(dns["fallback-filter"]?.objectValue?["domain"])
        XCTAssertEqual(config["hosts"]?.objectValue?["new.example"]?.stringValue, "192.0.2.2")
        XCTAssertNil(config["hosts"]?.objectValue?["old.example"])
        XCTAssertEqual(config["tun"]?.objectValue?["mtu"]?.intValue, 1400)
        XCTAssertEqual(config["tun"]?.objectValue?["enable"]?.boolValue, false)
        XCTAssertEqual(config["tun"]?.objectValue?["stack"]?.stringValue, "system")
        XCTAssertEqual(config["extra"]?.objectValue?["nested"]?.objectValue?["a"]?.intValue, 1)
        XCTAssertEqual(config["extra"]?.objectValue?["nested"]?.objectValue?["b"]?.intValue, 2)
        XCTAssertEqual(config["new-top"]?.stringValue, "added")

        // Merge then script order, global before profile.
        let globalMerge = try parseYAML("order: mergeGlobal\nnested:\n  g: 1\n")
        let profileMerge = try parseYAML("order: mergeProfile\nnested:\n  p: 2\n")
        let globalScript = "console.log('g'); function main(config){ config.order = 'global'; config.nested = {winner: 'global'}; return config; }"
        let profileScript = "console.log('p'); function main(config){ config.order = 'profile'; config.nested.winner = 'profile'; return config; }"
        let orderedRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("order: base\nnested:\n  b: 0\n"),
            profileName: "Order",
            globalMerge: globalMerge,
            globalScript: globalScript,
            profileMerge: profileMerge,
            profileScript: profileScript,
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        let ordered = try XCTUnwrap(orderedRendered.config.objectValue)
        XCTAssertEqual(ordered["order"]?.stringValue, "profile")
        XCTAssertEqual(ordered["nested"]?.objectValue?["winner"]?.stringValue, "profile")
        XCTAssertEqual(ordered["nested"]?.objectValue?["p"]?.intValue, 2)
        XCTAssertEqual(orderedRendered.scriptLogs["global"]?.first?.message, "g")
        XCTAssertEqual(orderedRendered.scriptLogs["profile"]?.first?.message, "p")

        // Non-mapping merges are ignored.
        let nullMerge = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("a: 1\n"),
            profileName: "Null",
            globalMerge: .null,
            profileMerge: .array([.string("ignored")]),
            clashConfig: ClashConfig(mapping: [:]),
            verge: VergeConfig()
        ))
        XCTAssertEqual(nullMerge.config.objectValue?["a"]?.intValue, 1)
    }

    // MARK: DNS override

    func testDNSOverrideMergesOnlySetFieldsAndEnforcesThem() throws {
        let dnsConfig = try parseYAML("""
        dns:
          ipv6: true
          nameserver: [8.8.8.8]
          nameserver-policy:
            settings.example: 8.8.8.8
          proxy-server-nameserver: []
          fallback: null
          listen: '  '
        hosts:
          settings.example: 192.0.2.2
        """)
        let script = """
        function main(config, profileName) {
          config.dns.ipv6 = false;
          config.dns.nameserver = ["4.4.4.4"];
          config.dns["nameserver-policy"] = { "script.example": "4.4.4.4" };
          config.dns["proxy-server-nameserver"] = ["4.4.4.4"];
          config.dns["fallback"] = ["4.4.4.4"];
          config.hosts = { "script.example": "192.0.2.4" };
          return config;
        }
        """
        let base = try parseYAML("""
        dns:
          nameserver: [9.9.9.9]
          nameserver-policy:
            profile.example: 9.9.9.9
        hosts:
          profile.example: 192.0.2.1
        """)
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: base,
            profileName: "DNS",
            profileScript: script,
            clashConfig: ClashConfig.template(),
            verge: VergeConfig(),
            dnsConfig: dnsConfig,
            dnsOverrideEnabled: true
        ))
        let config = try XCTUnwrap(rendered.config.objectValue)
        let dns = try XCTUnwrap(config["dns"]?.objectValue)
        XCTAssertEqual(dns["ipv6"]?.boolValue, true)
        XCTAssertEqual(dns["nameserver"]?.arrayValue?.compactMap(\.stringValue), ["8.8.8.8"])
        XCTAssertEqual(dns["nameserver-policy"]?.objectValue?["settings.example"]?.stringValue, "8.8.8.8")
        XCTAssertNil(dns["nameserver-policy"]?.objectValue?["profile.example"])
        XCTAssertEqual(dns["proxy-server-nameserver"]?.arrayValue?.compactMap(\.stringValue), ["4.4.4.4"])
        XCTAssertEqual(dns["fallback"]?.arrayValue?.compactMap(\.stringValue), ["4.4.4.4"])
        XCTAssertEqual(config["hosts"]?.objectValue?["settings.example"]?.stringValue, "192.0.2.2")
        XCTAssertNil(config["hosts"]?.objectValue?["script.example"])
        XCTAssertTrue(rendered.discardedKeys.contains("dns.ipv6"))
        XCTAssertTrue(rendered.discardedKeys.contains("dns.nameserver"))
        XCTAssertTrue(rendered.discardedKeys.contains("dns.nameserver-policy"))
        XCTAssertTrue(rendered.discardedKeys.contains("hosts"))
        XCTAssertFalse(rendered.discardedKeys.contains("dns.proxy-server-nameserver"))
        XCTAssertFalse(rendered.discardedKeys.contains("dns.fallback"))

        // Disabled override ignores the DNS config entirely.
        let disabled = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: base,
            profileName: "DNS",
            clashConfig: ClashConfig.template(),
            verge: VergeConfig(),
            dnsConfig: dnsConfig,
            dnsOverrideEnabled: false
        ))
        XCTAssertEqual(disabled.config["dns"]?.objectValue?["nameserver"]?.arrayValue?.compactMap(\.stringValue), ["9.9.9.9"])
        XCTAssertEqual(disabled.config["hosts"]?.objectValue?["profile.example"]?.stringValue, "192.0.2.1")

        // Legacy layout without a `dns` root, plus fake-ip-range6 completion.
        let legacyDNSConfig = try parseYAML("""
        ipv6: true
        enhanced-mode: fake-ip
        nameserver: [8.8.8.8]
        """)
        let legacyRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("dns: {enable: true, enhanced-mode: fake-ip}\n"),
            profileName: "Legacy DNS",
            clashConfig: ClashConfig.template(),
            verge: VergeConfig(),
            dnsConfig: legacyDNSConfig,
            dnsOverrideEnabled: true
        ))
        let legacyDNS = legacyRendered.config["dns"]?.objectValue
        XCTAssertEqual(legacyDNS?["ipv6"]?.boolValue, true)
        XCTAssertEqual(legacyDNS?["nameserver"]?.arrayValue?.compactMap(\.stringValue), ["8.8.8.8"])
        XCTAssertEqual(legacyDNS?["fake-ip-range6"]?.stringValue, "2001:2::0/64")

        // Empty hosts map does not override profile hosts.
        let emptyHostsConfig = try parseYAML("hosts: {}\ndns:\n  nameserver: [1.1.1.1]\n")
        let hostsRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("hosts:\n  keep.example: 192.0.2.9\n"),
            profileName: "Hosts",
            clashConfig: ClashConfig.template(),
            verge: VergeConfig(),
            dnsConfig: emptyHostsConfig,
            dnsOverrideEnabled: true
        ))
        XCTAssertEqual(hostsRendered.config["hosts"]?.objectValue?["keep.example"]?.stringValue, "192.0.2.9")
    }

    // MARK: Scripts

    func testScriptTransformConsoleLogsAndTemplateSkip() throws {
        let script = """
        console.log("hello", {a: 1});
        console.info("info");
        console.warn("warn");
        console.error("error");
        console.debug("debug");
        console.table([1]);
        console.log(42);
        function main(config, profileName) {
          config["Profile-Name"] = profileName;
          config.MiXeD = "value";
          config.extra = {nested: {x: 2}};
          if ('base-key' in config) config.seen = true;
          return config;
        }
        """
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("Base-Key: yes\nextra:\n  nested:\n    x: 1\n    y: 3\n"),
            profileName: "My Profile",
            profileScript: script,
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        let config = try XCTUnwrap(rendered.config.objectValue)
        XCTAssertEqual(config["profile-name"]?.stringValue, "My Profile")
        XCTAssertEqual(config["mixed"]?.stringValue, "value")
        XCTAssertEqual(config["seen"]?.boolValue, true)
        XCTAssertEqual(config["extra"]?.objectValue?["nested"]?.objectValue?["x"]?.intValue, 2)
        let logs = try XCTUnwrap(rendered.scriptLogs["profile"])
        XCTAssertEqual(logs.map(\.level), ["log", "info", "warn", "error", "debug", "table", "log"])
        XCTAssertEqual(logs[0].message, "hello {\n  \"a\": 1\n}")
        XCTAssertEqual(logs[1].message, "info")
        XCTAssertEqual(logs[2].message, "warn")
        XCTAssertEqual(logs[3].message, "error")
        XCTAssertEqual(logs[4].message, "debug")
        XCTAssertEqual(logs[5].message, "[\n  1\n]")
        XCTAssertEqual(logs[6].message, "42")

        // Identity template script is skipped but still lowercases top-level keys.
        let templateRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("MiXeD: true\na: 1\n"),
            profileName: "Template",
            profileScript: ClashDefaults.itemScriptTemplate + "\n",
            clashConfig: ClashConfig(mapping: [:]),
            verge: VergeConfig()
        ))
        XCTAssertEqual(templateRendered.config.objectValue?["mixed"]?.boolValue, true)
        XCTAssertNil(templateRendered.config.objectValue?["MiXeD"])
        XCTAssertTrue(templateRendered.scriptLogs.isEmpty)
    }

    func testInvalidScriptFallbackKeepsInputAndLogs() throws {
        let badScripts = [
            "function main( {",
            "function main(config){ throw new Error('boom'); }",
            "function main(config){ return 42; }",
            "function main(config){ return [1, 2]; }",
            "function main(config){ return null; }",
            "var x = 1;",
        ]
        for script in badScripts {
            let rendered = try ConfigRenderer.render(RuntimeRenderInput(
                profileConfig: try parseYAML("mode: rule\nfoo: bar\n"),
                profileName: "Bad",
                profileScript: script,
                clashConfig: ClashConfig.template(),
                verge: VergeConfig()
            ))
            XCTAssertEqual(rendered.config.objectValue?["foo"]?.stringValue, "bar", "script: \(script)")
            XCTAssertEqual(rendered.config.objectValue?["mode"]?.stringValue, "rule", "script: \(script)")
            let logs = rendered.scriptLogs["profile"] ?? []
            XCTAssertTrue(logs.contains(where: { $0.level == "exception" }), "script: \(script) logs: \(logs)")
        }

        let consoleBeforeThrow = """
        function main(config) {
          console.log("before");
          console.warn("second");
          throw new Error("boom");
        }
        """
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("foo: bar\n"),
            profileName: "Throw",
            profileScript: consoleBeforeThrow,
            clashConfig: ClashConfig(mapping: [:]),
            verge: VergeConfig()
        ))
        let logs = rendered.scriptLogs["profile"] ?? []
        XCTAssertEqual(logs.filter { $0.level == "log" }.first?.message, "before")
        XCTAssertEqual(logs.filter { $0.level == "warn" }.first?.message, "second")
        let exception = try XCTUnwrap(logs.first(where: { $0.level == "exception" }))
        XCTAssertTrue(exception.message.contains("boom"))
        XCTAssertEqual(rendered.config.objectValue?["foo"]?.stringValue, "bar")
    }

    // MARK: Authoritative fields

    func testAuthoritativeKeysEnforcementAndDiscardedKeys() throws {
        var clash = ClashConfig.template()
        clash.mapping["tun"] = .object([
            "enable": .bool(false),
            "stack": .string("system"),
            "mtu": .int(1400),
        ])
        clash.mapping["allow-lan"] = .bool(true)
        var verge = VergeConfig()
        verge.enableTunMode = true
        let profile = try parseYAML("""
        mode: rule
        allow-lan: true
        bind-address: 127.0.0.1
        dns:
          enable: true
          enhanced-mode: fake-ip
        tun:
          enable: true
        """)
        let merge = try parseYAML("""
        mixed-port: 1080
        secret: hacked
        tun:
          mtu: 900
          enable: true
        """)
        let script = """
        function main(config) {
          config["MIXED-PORT"] = 2080;
          config.secret = "hacked-again";
          config.tun.mtu = 800;
          config.tun.enable = false;
          config["allow-lan"] = false;
          config.dns.enable = false;
          config["socks-port"] = 1080;
          config["extra-key"] = "kept";
          return config;
        }
        """
        let dnsConfig = try parseYAML("dns:\n  enable: true\n")
        let rendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: profile,
            profileName: "Auth",
            profileMerge: merge,
            profileScript: script,
            clashConfig: clash,
            verge: verge,
            dnsConfig: dnsConfig,
            dnsOverrideEnabled: true
        ))
        let config = try XCTUnwrap(rendered.config.objectValue)
        XCTAssertEqual(config["mixed-port"]?.intValue, 7897)
        XCTAssertEqual(config["secret"]?.stringValue, clash.secret)
        XCTAssertEqual(config["allow-lan"]?.boolValue, true)
        XCTAssertEqual(config["bind-address"]?.stringValue, "127.0.0.1")
        XCTAssertEqual(config["tun"]?.objectValue?["mtu"]?.intValue, 1400)
        XCTAssertEqual(config["tun"]?.objectValue?["enable"]?.boolValue, true)
        XCTAssertEqual(config["dns"]?.objectValue?["enable"]?.boolValue, true)
        XCTAssertNil(config["socks-port"])
        XCTAssertEqual(config["extra-key"]?.stringValue, "kept")
        for key in ["mixed-port", "secret", "tun.mtu", "tun.enable", "allow-lan", "dns.enable", "socks-port"] {
            XCTAssertTrue(rendered.discardedKeys.contains(key), "missing discarded key \(key) in \(rendered.discardedKeys)")
            XCTAssertEqual(rendered.discardedKeys.filter { $0 == key }.count, 1, "duplicate discarded key \(key)")
        }
        let profileLogs = rendered.scriptLogs["profile"] ?? []
        XCTAssertTrue(profileLogs.contains(where: { entry in
            entry.level == "warn" && entry.message.contains("`mixed-port` is managed by Settings")
        }))
        XCTAssertTrue(profileLogs.contains(where: { entry in
            entry.level == "warn" && entry.message.contains("`tun.mtu` is managed by Settings")
        }))

        // Profile-provided GUI tun keys are authoritative even without a clash tun entry.
        let profileTunRendered = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("tun:\n  enable: false\n  mtu: 1400\n"),
            profileName: "TunAuth",
            profileScript: "function main(config) { config.tun.mtu = 900; return config; }",
            clashConfig: ClashConfig.template(),
            verge: VergeConfig()
        ))
        XCTAssertEqual(profileTunRendered.config.objectValue?["tun"]?.objectValue?["mtu"]?.intValue, 1400)
        XCTAssertTrue(profileTunRendered.discardedKeys.contains("tun.mtu"))
    }

    // MARK: validateScript

    func testValidateScript() throws {
        XCTAssertTrue(try ConfigRenderer.validateScript(ClashDefaults.itemScriptTemplate))
        XCTAssertTrue(try ConfigRenderer.validateScript("const main = config => config;"))
        XCTAssertTrue(try ConfigRenderer.validateScript("console.warn('setup'); console.table([1]); function main(config) { return config; }"))
        XCTAssertTrue(try ConfigRenderer.validateScript("function main() { throw new Error('not called'); }"))
        XCTAssertFalse(try ConfigRenderer.validateScript("// function main goes here"))
        XCTAssertFalse(try ConfigRenderer.validateScript("const main = 42;"))
        XCTAssertThrowsError(try ConfigRenderer.validateScript("function main( {")) { error in
            XCTAssertTrue(error is ScriptError)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertThrowsError(try ConfigRenderer.validateScript("throw new Error('setup failed'); function main(config) { return config; }")) { error in
            XCTAssertTrue(error is ScriptError)
        }
    }

    // MARK: Post processing

    func testPostProcessingBindAddressProxyGroupsTunnelsAndMTU() throws {
        let loopbacks = ["localhost", "127.0.0.1", "127.0.0.2", "127.1", "::1", "[::1]", "0:0:0:0:0:0:0:1"]
        for address in loopbacks {
            let profile = try parseYAML("allow-lan: true\nbind-address: \"\(address)\"\n")
            let rendered = try ConfigRenderer.render(RuntimeRenderInput(
                profileConfig: profile,
                profileName: "LAN",
                clashConfig: ClashConfig(mapping: ["allow-lan": .bool(true)]),
                verge: VergeConfig()
            ))
            XCTAssertEqual(rendered.config["bind-address"]?.stringValue, address, "explicit loopback bind must be preserved: \(address)")
        }
        let custom = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("allow-lan: true\nbind-address: 192.168.1.2\n"),
            profileName: "LAN",
            clashConfig: ClashConfig(mapping: ["allow-lan": .bool(true)]),
            verge: VergeConfig()
        ))
        XCTAssertEqual(custom.config["bind-address"]?.stringValue, "192.168.1.2")
        let lanDisabled = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("allow-lan: false\nbind-address: 127.0.0.1\n"),
            profileName: "LAN",
            clashConfig: ClashConfig(mapping: ["allow-lan": .bool(false)]),
            verge: VergeConfig()
        ))
        XCTAssertEqual(lanDisabled.config["bind-address"]?.stringValue, "127.0.0.1")

        let cleanProfile = try parseYAML("""
        proxies:
          - name: alive
            type: ss
            server: 1.1.1.1
            port: 443
            cipher: aes-128-gcm
            password: x
        proxy-providers:
          provA:
            type: http
            url: https://example.com/p.yaml
        proxy-groups:
          - name: manual
            type: select
            proxies: [alive, missing, DIRECT]
          - name: providerGroup
            type: select
            use: [provA, ghostProv]
            proxies: [dynamic, DIRECT]
          - name: ghostProviderGroup
            type: select
            use: [ghostProv]
            proxies: [ghost, REJECT]
        tunnels:
          - proxy: alive
            port: 123
          - proxy: missing
            port: 124
          - proxy: DIRECT
          - proxy: REJECT
          - proxy: PASS
        """)
        let cleaned = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: cleanProfile,
            profileName: "Clean",
            clashConfig: ClashConfig(mapping: [:]),
            verge: VergeConfig()
        ))
        let groups = try XCTUnwrap(cleaned.config.objectValue?["proxy-groups"]?.arrayValue)
        func group(_ name: String) -> [String: YAMLValue]? {
            groups.compactMap(\.objectValue).first { $0["name"]?.stringValue == name }
        }
        XCTAssertEqual(group("manual")?["proxies"]?.arrayValue?.compactMap(\.stringValue), ["alive", "DIRECT"])
        XCTAssertEqual(group("providerGroup")?["use"]?.arrayValue?.compactMap(\.stringValue), ["provA"])
        XCTAssertEqual(group("providerGroup")?["proxies"]?.arrayValue?.compactMap(\.stringValue), ["dynamic", "DIRECT"])
        XCTAssertEqual(group("ghostProviderGroup")?["use"]?.arrayValue?.count, 0)
        XCTAssertEqual(group("ghostProviderGroup")?["proxies"]?.arrayValue?.compactMap(\.stringValue), ["REJECT"])
        let tunnels = try XCTUnwrap(cleaned.config.objectValue?["tunnels"]?.arrayValue)
        XCTAssertEqual(tunnels.map { $0.objectValue?["proxy"]?.stringValue }, ["alive", nil, "DIRECT", "REJECT", nil])
        XCTAssertEqual(tunnels[0].objectValue?["port"]?.intValue, 123)
        XCTAssertEqual(tunnels[1].objectValue?["port"]?.intValue, 124)

        // Null mtu gets the default too.
        let nullMTU = try ConfigRenderer.render(RuntimeRenderInput(
            profileConfig: try parseYAML("tun:\n  enable: false\n  mtu:\n"),
            profileName: "MTU",
            clashConfig: ClashConfig(mapping: [:]),
            verge: VergeConfig()
        ))
        XCTAssertEqual(nullMTU.config["tun"]?.objectValue?["mtu"]?.intValue, 1500)
    }
}
