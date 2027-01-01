import AppKit
import SwiftUI
import ClashVergeCore

// MARK: - Shared field

struct SettingsField<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.vergeTextSecondary)
            content()
        }
    }
}

// MARK: - Ports

struct PortSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var mixed = ""
    @State private var socks = ""
    @State private var http = ""
    @State private var redir = ""
    @State private var socksEnabled = false
    @State private var httpEnabled = false
    @State private var redirEnabled = false
    @State private var saving = false
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.clash.portConfig"), subtitle: l10n.t("native.settings.verge.portsHint"), width: 460) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 10) {
                    SettingsField(l10n.t("native.settings.verge.portMixed")) {
                        TextField("7897", text: $mixed).textFieldStyle(.roundedBorder).frame(width: 95)
                    }
                    SettingsField(l10n.t("native.settings.verge.portSocks")) {
                        TextField("7898", text: $socks).textFieldStyle(.roundedBorder).frame(width: 95)
                    }
                    SettingsField(l10n.t("native.settings.verge.portHTTP")) {
                        TextField("7899", text: $http).textFieldStyle(.roundedBorder).frame(width: 95)
                    }
                    SettingsField(l10n.t("native.settings.verge.portRedir")) {
                        TextField("7895", text: $redir).textFieldStyle(.roundedBorder).frame(width: 95)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(l10n.t("native.settings.verge.portSocks") + " · " + l10n.t("native.settings.verge.enabled"), isOn: $socksEnabled)
                    Toggle(l10n.t("native.settings.verge.portHTTP") + " · " + l10n.t("native.settings.verge.enabled"), isOn: $httpEnabled)
                    Toggle(l10n.t("native.settings.verge.portRedir") + " · " + l10n.t("native.settings.verge.enabled"), isOn: $redirEnabled)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12.5))
                Button(l10n.t("settings.modals.clashPort.actions.random")) {
                    var used = Set<Int>()
                    func next() -> Int {
                        var value = Int.random(in: 15000...45000)
                        while used.contains(value) { value = Int.random(in: 15000...45000) }
                        used.insert(value)
                        return value
                    }
                    mixed = String(next())
                    socks = String(next())
                    http = String(next())
                    redir = String(next())
                }
                .buttonStyle(.verge())
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                primaryDisabled: saving || model.isApplyingConfig,
                onCancel: { dismiss() },
                onPrimary: {
                    guard let m = Int(mixed), let s = Int(socks), let h = Int(http), let r = Int(redir) else {
                        localError = l10n.t("settings.modals.clashPort.messages.invalidPort")
                        return
                    }
                    saving = true
                    localError = nil
                    Task {
                        let ok = await model.applyPortSettings(mixed: m, socks: s, http: h, redir: r, socksEnabled: socksEnabled, httpEnabled: httpEnabled, redirEnabled: redirEnabled)
                        saving = false
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("settings.modals.clashPort.messages.saveFailed") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            mixed = String(model.clash.mixedPort)
            socks = String(model.verge.vergeSocksPort)
            http = String(model.verge.vergePort)
            redir = String(model.verge.vergeRedirPort)
            socksEnabled = model.verge.vergeSocksEnabled
            httpEnabled = model.verge.vergeHttpEnabled
            redirEnabled = model.verge.vergeRedirEnabled
        }
    }
}

// MARK: - External controller

struct ExternalControllerSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = false
    @State private var address = ""
    @State private var secret = ""
    @State private var saving = false
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.clash.external"), subtitle: l10n.t("native.settings.verge.controllerHint"), width: 480) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(l10n.t("native.settings.verge.controllerEnable"), isOn: $enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12.5))
                SettingsField(l10n.t("native.settings.verge.controllerAddress")) {
                    TextField("127.0.0.1:9097", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                }
                SettingsField(l10n.t("native.settings.verge.controllerSecret")) {
                    HStack(spacing: 7) {
                        TextField("", text: $secret)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                        Button {
                            model.copyToClipboard(secret, toast: l10n.t("native.common.copied"))
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11.5))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.verge())
                    }
                }
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                primaryDisabled: saving || model.isApplyingConfig,
                onCancel: { dismiss() },
                onPrimary: {
                    saving = true
                    localError = nil
                    Task {
                        let ok = await model.applyExternalController(enabled: enabled, address: address, secret: secret)
                        saving = false
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            enabled = model.verge.enableExternalController
            address = model.clash.externalController
            secret = model.clash.secret
        }
    }
}

// MARK: - Web UI

struct WebUISheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var saving = false
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.clash.webUI"), subtitle: l10n.t("native.settings.verge.webUIHint"), width: 540) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        CodeEditor(text: $text, minHeight: 160)
                        if let localError { ErrorBanner(message: localError) }
                        if !model.verge.webUIList.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(l10n.t("native.settings.verge.webUIConfigured"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.vergeTextSecondary)
                                ForEach(Array(model.verge.webUIList.enumerated()), id: \.offset) { _, template in
                                    HStack(spacing: 8) {
                                        Image(systemName: "safari")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.vergeAccent)
                                        Text(template)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Button(l10n.t("settings.modals.webUI.actions.openUrl")) {
                                            if let url = model.webUIURL(template: template) {
                                                NSWorkspace.shared.open(url)
                                            } else {
                                                model.showError(l10n.t("settings.modals.webUI.errors.invalidServer", ["server": template]))
                                            }
                                        }
                                        .buttonStyle(.verge())
                                        .disabled(!model.isCoreRunning)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 420)
            }
            .padding(22)
            SheetFooter(
                primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                primaryDisabled: saving,
                onCancel: { dismiss() },
                onPrimary: {
                    saving = true
                    localError = nil
                    let urls = text.split(separator: "\n").map { String($0) }
                    Task {
                        let ok = await model.saveWebUIList(urls)
                        saving = false
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            text = model.verge.webUIList.joined(separator: "\n")
        }
    }
}

// MARK: - DNS

struct DNSSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = false
    @State private var content = ""
    @State private var saving = false
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.clash.dnsEditor"), subtitle: l10n.t("native.settings.verge.dnsHint"), width: 660) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Toggle(l10n.t("settings.sections.clash.form.fields.dnsOverwrite"), isOn: $enabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    if let name = model.currentProfile?.name {
                        Badge(text: name, tone: .accent, icon: "doc.text", compact: true)
                    }
                }
                CodeEditor(text: $content, minHeight: 350)
                if let localError { ErrorBanner(message: localError) }
                Text(l10n.t("settings.modals.dns.dialog.warning"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.vergeTextTertiary)
            }
            .padding(22)
            SheetFooter(
                primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                primaryDisabled: saving || model.currentProfile == nil,
                onCancel: { dismiss() },
                onPrimary: {
                    saving = true
                    localError = nil
                    Task {
                        let ok = await model.saveDNSOverride(enabled: enabled, content: content)
                        saving = false
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("settings.modals.dns.errors.invalid") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            enabled = model.activeDNSOverride
            let existing = model.store.loadDNSConfig()
            content = existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AppModel.defaultDNSConfigTemplate : existing
        }
    }
}

// MARK: - TUN

struct TunSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var stack = "system"
    @State private var device = ""
    @State private var autoRoute = true
    @State private var strictRoute = false
    @State private var autoDetect = true
    @State private var dnsHijack = "any:53"
    @State private var mtu = "1500"
    @State private var saving = false
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.verge.tunSettings"), subtitle: l10n.t("native.settings.verge.restartHint"), width: 500) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top, spacing: 12) {
                    SettingsField(l10n.t("native.settings.verge.tunStack")) {
                        Picker("", selection: $stack) {
                            Text("system").tag("system")
                            Text("gvisor").tag("gvisor")
                            Text("mixed").tag("mixed")
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 130)
                    }
                    SettingsField(l10n.t("native.settings.verge.tunDevice")) {
                        TextField("utun", text: $device).textFieldStyle(.roundedBorder)
                    }
                    SettingsField(l10n.t("native.settings.verge.tunMTU")) {
                        TextField("1500", text: $mtu).textFieldStyle(.roundedBorder).frame(width: 82)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(l10n.t("native.settings.verge.tunAutoRoute"), isOn: $autoRoute)
                    Toggle(l10n.t("native.settings.verge.tunStrictRoute"), isOn: $strictRoute)
                    Toggle(l10n.t("native.settings.verge.tunAutoDetect"), isOn: $autoDetect)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12.5))
                SettingsField(l10n.t("native.settings.verge.tunDNSHijack")) {
                    TextField("any:53", text: $dnsHijack)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                }
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                primaryDisabled: saving,
                onCancel: { dismiss() },
                onPrimary: {
                    guard let mtuValue = Int(mtu), (576...65535).contains(mtuValue) else {
                        localError = l10n.t("native.settings.verge.invalidMtu")
                        return
                    }
                    saving = true
                    localError = nil
                    Task {
                        let ok = await model.applyTunSettings(stack: stack, autoRoute: autoRoute, strictRoute: strictRoute, autoDetect: autoDetect, dnsHijack: dnsHijack, mtu: mtuValue, device: device)
                        saving = false
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            stack = model.clash.tunStack
            device = model.clash.tunDevice
            autoRoute = model.clash.tunAutoRoute
            strictRoute = model.clash.tunStrictRoute
            autoDetect = model.clash.tunAutoDetectInterface
            dnsHijack = model.clash.tunDNSHijack
            mtu = String(model.clash.tunMTU)
        }
    }
}

// MARK: - System proxy

struct SystemProxySettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var host = "127.0.0.1"
    @State private var useDefaultBypass = true
    @State private var bypass = ""
    @State private var saving = false
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.system.proxySettings"), width: 520) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 10) {
                    Badge(text: model.verge.enableSystemProxy ? l10n.t("shared.statuses.enabled") : l10n.t("shared.statuses.disabled"), tone: model.verge.enableSystemProxy ? .success : .neutral)
                    if let service = model.primaryNetworkService {
                        Text(service)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.vergeTextSecondary)
                    }
                    Spacer()
                    Text("\(model.verge.proxyHost):\(model.clash.mixedPort)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
                SettingsField(l10n.t("native.settings.verge.proxyHost")) {
                    TextField("127.0.0.1", text: $host)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                }
                Toggle(l10n.t("native.settings.verge.useDefaultBypass"), isOn: $useDefaultBypass)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12.5))
                SettingsField(l10n.t("native.settings.verge.bypass")) {
                    TextField(l10n.t("native.common.none"), text: $bypass)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
                Text(ClashDefaults.defaultBypass)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Color.vergeTextTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                primaryDisabled: saving,
                onCancel: { dismiss() },
                onPrimary: {
                    saving = true
                    localError = nil
                    Task {
                        let ok = await model.saveSystemProxySettings(host: host, useDefaultBypass: useDefaultBypass, bypass: bypass)
                        saving = false
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            host = model.verge.proxyHost
            useDefaultBypass = model.verge.useDefaultBypass
            bypass = model.verge.systemProxyBypass
        }
    }
}

// MARK: - Theme

struct ThemeSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var hex = ""
    @State private var localError: String?
    @State private var loaded = false

    private let presets = ["#2E78F0", "#0E8F94", "#1E9E55", "#D97706", "#D13B3B", "#7455D6", "#DB2777", "#475569"]

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.verge.theme"), width: 440) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsField(l10n.t("native.settings.verge.primaryColor")) {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(hex: hex) ?? Color.vergeAccent)
                            .frame(width: 38, height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
                        TextField(l10n.t("native.settings.verge.colorHex"), text: $hex)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                    }
                }
                HStack(spacing: 9) {
                    ForEach(presets, id: \.self) { preset in
                        Button {
                            hex = preset
                        } label: {
                            Circle()
                                .fill(Color(hex: preset) ?? .vergeAccent)
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: hex.lowercased() == preset.lowercased() ? 2.5 : 0)
                                        .padding(2.5)
                                )
                                .overlay(Circle().strokeBorder(Color.vergeBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                Button(l10n.t("native.settings.verge.resetColors")) {
                    hex = ""
                }
                .buttonStyle(.verge())
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: l10n.t("shared.actions.save"),
                onCancel: { dismiss() },
                onPrimary: {
                    let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty, Color(hex: trimmed) == nil {
                        localError = l10n.t("native.settings.verge.colorInvalid")
                        return
                    }
                    var copy = model.verge
                    if trimmed.isEmpty {
                        copy.themeSetting.primaryColor = nil
                    } else {
                        copy.themeSetting.primaryColor = trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
                    }
                    Task {
                        let ok = await model.commitVerge(copy)
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            hex = model.verge.themeSetting.primaryColor ?? ""
        }
    }
}

// MARK: - Layout

struct LayoutSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var trafficGraph = true
    @State private var memoryUsage = true
    @State private var collapseNavbar = false
    @State private var traySpeed = false
    @State private var layoutColumn = 0
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.verge.layout"), width: 480) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle(l10n.t("native.settings.verge.layoutTrafficGraph"), isOn: $trafficGraph)
                    Toggle(l10n.t("native.settings.verge.layoutMemory"), isOn: $memoryUsage)
                    Toggle(l10n.t("native.settings.verge.layoutCollapse"), isOn: $collapseNavbar)
                    Toggle(l10n.t("native.settings.verge.layoutTraySpeed"), isOn: $traySpeed)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12.5))
                Divider().opacity(0.6)
                Stepper(value: $layoutColumn, in: 0...6) {
                    HStack {
                        Text(l10n.t("native.settings.verge.layoutColumns"))
                            .font(.system(size: 12.5))
                        Spacer()
                        Text(layoutColumn == 0 ? l10n.t("settings.modals.misc.options.proxyLayoutColumns.auto") : "\(layoutColumn)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.vergeTextSecondary)
                    }
                }
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: l10n.t("shared.actions.save"),
                onCancel: { dismiss() },
                onPrimary: {
                    var copy = model.verge
                    copy.trafficGraph = trafficGraph
                    copy.enableMemoryUsage = memoryUsage
                    copy.collapseNavbar = collapseNavbar
                    copy.enableTraySpeed = traySpeed
                    copy.proxyLayoutColumn = layoutColumn
                    Task {
                        let ok = await model.commitVerge(copy)
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            trafficGraph = model.verge.trafficGraph
            memoryUsage = model.verge.enableMemoryUsage
            collapseNavbar = model.verge.collapseNavbar
            traySpeed = model.verge.enableTraySpeed
            layoutColumn = model.verge.proxyLayoutColumn
        }
    }
}

// MARK: - Miscellaneous

struct MiscSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var autoClose = true
    @State private var autoCheckUpdate = true
    @State private var builtinEnhanced = true
    @State private var latencyURL = ""
    @State private var latencyTimeout = "5000"
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.verge.misc"), width: 540) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 9) {
                        Toggle(l10n.t("native.settings.verge.miscAutoClose"), isOn: $autoClose)
                        Toggle(l10n.t("native.settings.verge.miscAutoCheckUpdate"), isOn: $autoCheckUpdate)
                        Toggle(l10n.t("native.settings.verge.miscBuiltinEnhanced"), isOn: $builtinEnhanced)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12.5))
                    Divider().opacity(0.6)
                    SettingsField(l10n.t("native.settings.verge.miscLatencyURL")) {
                        TextField(ClashDefaults.latencyTestURL, text: $latencyURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    SettingsField(l10n.t("native.settings.verge.miscLatencyTimeout")) {
                        TextField("5000", text: $latencyTimeout)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                    }
                    if let localError { ErrorBanner(message: localError) }
                    Text(l10n.t("native.settings.verge.restartHint"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.vergeTextTertiary)
                }
                .padding(22)
            }
            .frame(maxHeight: 440)
            SheetFooter(
                primaryTitle: l10n.t("shared.actions.save"),
                onCancel: { dismiss() },
                onPrimary: {
                    let trimmedURL = latencyURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    let loweredURL = trimmedURL.lowercased()
                    if !trimmedURL.isEmpty, !(loweredURL.hasPrefix("http://") || loweredURL.hasPrefix("https://")) {
                        localError = l10n.t("profiles.page.feedback.errors.invalidUrl")
                        return
                    }
                    guard let timeout = Int(latencyTimeout.trimmingCharacters(in: .whitespaces)), timeout >= 500, timeout <= 60000 else {
                        localError = l10n.t("native.settings.verge.invalidTimeoutRange")
                        return
                    }
                    let builtinChanged = builtinEnhanced != model.verge.enableBuiltinEnhanced
                    var copy = model.verge
                    copy.autoCloseConnection = autoClose
                    copy.autoCheckUpdate = autoCheckUpdate
                    copy.enableBuiltinEnhanced = builtinEnhanced
                    copy.defaultLatencyTest = trimmedURL.isEmpty ? ClashDefaults.latencyTestURL : trimmedURL
                    copy.defaultLatencyTimeout = timeout
                    Task {
                        let ok = await model.commitVerge(copy)
                        guard ok else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected"); return }
                        if builtinChanged, model.isCoreRunning { _ = await model.applyConfiguration() }
                        dismiss()
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            autoClose = model.verge.autoCloseConnection
            autoCheckUpdate = model.verge.autoCheckUpdate
            builtinEnhanced = model.verge.enableBuiltinEnhanced
            latencyURL = model.verge.defaultLatencyTest
            latencyTimeout = String(model.verge.defaultLatencyTimeout)
        }
    }
}

// MARK: - Network interfaces

struct NetworkInterfacesSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.clash.networkInterfaces"), width: 580) {
            ScrollView {
                VStack(spacing: 0) {
                    if model.networkInterfaces.isEmpty {
                        Text(l10n.t("native.settings.verge.interfacesEmpty"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.vergeTextSecondary)
                            .padding(28)
                    } else {
                        ForEach(Array(model.networkInterfaces.enumerated()), id: \.element.id) { index, item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    IconTile(systemName: "network", tint: .vergeTeal, size: 26)
                                    Text(item.name)
                                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    Spacer()
                                    if let mac = item.macAddress, !mac.isEmpty {
                                        Text(mac)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(Color.vergeTextTertiary)
                                    }
                                }
                                ForEach(item.addresses, id: \.self) { address in
                                    Text(address)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(Color.vergeTextSecondary)
                                        .textSelection(.enabled)
                                        .padding(.leading, 34)
                                }
                            }
                            .padding(.horizontal, 22)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if index < model.networkInterfaces.count - 1 { Divider().opacity(0.55).padding(.leading, 22) }
                        }
                    }
                }
            }
            .frame(maxHeight: 480)
            SheetFooter(primaryTitle: l10n.t("native.common.done"), showCancel: false, onCancel: { dismiss() }, onPrimary: { dismiss() })
        }
        .onAppear { model.refreshSystemInfo() }
    }
}

// MARK: - Tunnels

struct TunnelsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var saving = false
    @State private var localError: String?
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.clash.tunnels"), subtitle: l10n.t("native.settings.clash.tunnelsHint"), width: 620) {
            VStack(alignment: .leading, spacing: 12) {
                CodeEditor(text: $text, minHeight: 320)
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                primaryDisabled: saving,
                onCancel: { dismiss() },
                onPrimary: {
                    saving = true
                    localError = nil
                    Task {
                        let ok = await model.applyTunnels(yamlText: text)
                        saving = false
                        if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("shared.feedback.errors.unexpected") }
                    }
                }
            )
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            text = model.clash.mapping["tunnels"]?.serialize() ?? ""
        }
    }
}

// MARK: - Backup

struct BackupSettingsSheet: View {
    enum Tab: Int, CaseIterable, Identifiable {
        case local = 0
        case webdav = 1
        var id: Int { rawValue }
        var titleKey: String { self == .local ? "settings.modals.backup.tabs.local" : "settings.modals.backup.tabs.webdav" }
    }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .local
    @State private var webdavURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var restoreLocal: BackupRecord?
    @State private var deleteLocal: BackupRecord?
    @State private var restoreRemote: BackupRecord?
    @State private var deleteRemote: BackupRecord?
    @State private var savingConfig = false
    @State private var loaded = false

    private var webdavDirty: Bool {
        webdavURL.trimmingCharacters(in: .whitespacesAndNewlines) != model.verge.webdavURL
            || username.trimmingCharacters(in: .whitespacesAndNewlines) != model.verge.webdavUsername
            || password != model.webDAVPassword
    }

    var body: some View {
        SheetChrome(title: l10n.t("native.settings.verge.backup"), subtitle: l10n.t("settings.components.verge.advanced.tooltips.backupInfo"), width: 680) {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        autoBackupCard
                        Picker("", selection: $tab) {
                            ForEach(Tab.allCases) { item in
                                Text(l10n.t(item.titleKey)).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: tab) { newValue in
                            if newValue == .webdav { Task { await model.refreshWebDAVBackups() } }
                        }
                        if tab == .local { localSection } else { webDAVSection }
                    }
                    .padding(22)
                }
                .frame(maxHeight: 500)
                SheetFooter(primaryTitle: l10n.t("native.common.done"), showCancel: false, onCancel: { dismiss() }, onPrimary: {
                    dismiss()
                })
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            webdavURL = model.verge.webdavURL
            username = model.verge.webdavUsername
            password = model.webDAVPassword
            model.refreshLocalBackups()
        }
        .confirmationDialog(
            l10n.t("native.settings.verge.restoreTitle"),
            isPresented: Binding(get: { restoreLocal != nil }, set: { if !$0 { restoreLocal = nil } }),
            titleVisibility: .visible,
            presenting: restoreLocal
        ) { record in
            Button(l10n.t("native.settings.verge.restore"), role: .destructive) {
                restoreLocal = nil
                Task {
                    await model.restoreLocalBackup(named: record.filename)
                    dismiss()
                }
            }
            Button(l10n.t("shared.actions.cancel"), role: .cancel) { restoreLocal = nil }
        } message: { _ in Text(l10n.t("native.settings.verge.restoreConfirm")) }
        .confirmationDialog(
            l10n.t("native.settings.verge.deleteTitle"),
            isPresented: Binding(get: { deleteLocal != nil }, set: { if !$0 { deleteLocal = nil } }),
            titleVisibility: .visible,
            presenting: deleteLocal
        ) { record in
            Button(l10n.t("shared.actions.delete"), role: .destructive) {
                deleteLocal = nil
                Task { await model.deleteLocalBackup(named: record.filename) }
            }
            Button(l10n.t("shared.actions.cancel"), role: .cancel) { deleteLocal = nil }
        } message: { _ in Text(l10n.t("native.settings.verge.deleteConfirm")) }
        .confirmationDialog(
            l10n.t("native.settings.verge.restoreTitle"),
            isPresented: Binding(get: { restoreRemote != nil }, set: { if !$0 { restoreRemote = nil } }),
            titleVisibility: .visible,
            presenting: restoreRemote
        ) { record in
            Button(l10n.t("native.settings.verge.restore"), role: .destructive) {
                restoreRemote = nil
                Task {
                    await model.restoreWebDAVBackup(named: record.filename)
                    dismiss()
                }
            }
            Button(l10n.t("shared.actions.cancel"), role: .cancel) { restoreRemote = nil }
        } message: { _ in Text(l10n.t("native.settings.verge.restoreConfirm")) }
        .confirmationDialog(
            l10n.t("native.settings.verge.deleteTitle"),
            isPresented: Binding(get: { deleteRemote != nil }, set: { if !$0 { deleteRemote = nil } }),
            titleVisibility: .visible,
            presenting: deleteRemote
        ) { record in
            Button(l10n.t("shared.actions.delete"), role: .destructive) {
                deleteRemote = nil
                Task { await model.deleteWebDAVBackup(named: record.filename) }
            }
            Button(l10n.t("shared.actions.cancel"), role: .cancel) { deleteRemote = nil }
        } message: { _ in Text(l10n.t("native.settings.verge.deleteConfirm")) }
    }

    private var autoBackupCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                IconTile(systemName: "clock.arrow.circlepath", tint: .vergeTeal, size: 26)
                Text(l10n.t("native.settings.verge.autoBackup"))
                    .font(.system(size: 13, weight: .semibold))
            }
            Toggle(l10n.t("settings.modals.backup.auto.scheduleLabel"), isOn: Binding(
                get: { model.verge.enableAutoBackupSchedule },
                set: { value in model.setVerge(\.enableAutoBackupSchedule, value) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12.5))
            Stepper(value: Binding(
                get: { model.verge.autoBackupIntervalHours },
                set: { value in model.setVerge(\.autoBackupIntervalHours, value) }
            ), in: 1...168) {
                HStack {
                    Text(l10n.t("native.settings.verge.intervalHours"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Text("\(model.verge.autoBackupIntervalHours) \(l10n.t("shared.units.hours"))")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
            }
            .disabled(!model.verge.enableAutoBackupSchedule)
            Toggle(l10n.t("native.settings.verge.backupOnChange"), isOn: Binding(
                get: { model.verge.autoBackupOnChange },
                set: { value in model.setVerge(\.autoBackupOnChange, value) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12.5))
            Text(l10n.t("settings.modals.backup.auto.scheduleHelper"))
                .font(.system(size: 11))
                .foregroundStyle(Color.vergeTextTertiary)
        }
        .vergeCard(padding: 13, radius: 12)
    }

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    Task { await model.createLocalBackup() }
                } label: {
                    if model.backupBusy {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                            Text(l10n.t("native.settings.verge.backupNow"))
                        }
                    } else {
                        Label(l10n.t("native.settings.verge.backupNow"), systemImage: "plus.circle")
                    }
                }
                .buttonStyle(.verge(prominent: true))
                .disabled(model.backupBusy)
                Button {
                    if let url = Panels.chooseFile(title: l10n.t("settings.modals.backup.actions.importBackup"), allowedExtensions: ["zip"]) {
                        Task { await model.importLocalBackup(from: url) }
                    }
                } label: {
                    Label(l10n.t("settings.modals.backup.actions.importBackup"), systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.verge())
                Spacer()
                Button {
                    model.refreshLocalBackups()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.verge())
            }
            if model.localBackups.isEmpty {
                Text(l10n.t("native.settings.verge.noBackups"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 26)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.vergeFillSubtle))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.localBackups.enumerated()), id: \.element.id) { index, record in
                        backupRow(record: record, remote: false,
                            onRestore: { restoreLocal = record },
                            onExport: {
                                if let url = Panels.saveFile(title: l10n.t("settings.modals.backup.actions.exportBackup"), defaultName: record.filename, allowedExtensions: ["zip"]) {
                                    model.exportLocalBackup(named: record.filename, to: url)
                                }
                            },
                            onDelete: { deleteLocal = record }
                        )
                        if index < model.localBackups.count - 1 { Divider().opacity(0.5) }
                    }
                }
                .vergeCard(padding: 12, radius: 12)
            }
        }
    }

    private var webDAVSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            SettingsField(l10n.t("native.settings.verge.webdavUrl")) {
                TextField("https://dav.example.com/backups/", text: $webdavURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            HStack(alignment: .bottom, spacing: 10) {
                SettingsField(l10n.t("native.settings.verge.webdavUsername")) {
                    TextField(l10n.t("settings.modals.backup.fields.username"), text: $username)
                        .textFieldStyle(.roundedBorder)
                }
                SettingsField(l10n.t("native.settings.verge.webdavPassword")) {
                    SecureField("••••••••", text: $password)
                        .textFieldStyle(.roundedBorder)
                }
            }
            HStack(spacing: 8) {
                Button {
                    savingConfig = true
                    Task {
                        _ = await model.saveWebDAVConfig(url: webdavURL, username: username, password: password)
                        savingConfig = false
                    }
                } label: {
                    if savingConfig {
                        ProgressView().controlSize(.mini).scaleEffect(0.7)
                    } else {
                        Label(l10n.t("shared.actions.save"), systemImage: "checkmark")
                    }
                }
                .buttonStyle(.verge(prominent: true))
                .disabled(savingConfig || model.backupBusy)
                Button {
                    Task {
                        await model.refreshWebDAVBackups()
                        webdavURL = model.verge.webdavURL
                        username = model.verge.webdavUsername
                        password = model.webDAVPassword
                    }
                } label: {
                    Label(l10n.t("native.settings.verge.refreshWebdav"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.verge())
                .disabled(savingConfig || model.backupBusy || webdavDirty || model.verge.webdavURL.isEmpty)
                Button {
                    Task {
                        await model.uploadWebDAVBackup()
                        localBackupsUpdated()
                    }
                } label: {
                    if model.backupBusy {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                            Text(l10n.t("native.settings.verge.uploadWebdav"))
                        }
                    } else {
                        Label(l10n.t("native.settings.verge.uploadWebdav"), systemImage: "icloud.and.arrow.up")
                    }
                }
                .buttonStyle(.verge())
                .disabled(model.backupBusy || savingConfig || webdavDirty || model.verge.webdavURL.isEmpty)
                Spacer()
            }
            if webdavDirty {
                Text(l10n.t("native.settings.verge.webdavSaveFirst"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.vergeWarning)
            }
            if model.webDAVBackups.isEmpty {
                Text(l10n.t("native.settings.verge.noBackups"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.vergeFillSubtle))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.webDAVBackups.enumerated()), id: \.element.id) { index, record in
                        backupRow(record: record, remote: true,
                            onRestore: { restoreRemote = record },
                            onExport: nil,
                            onDelete: { deleteRemote = record }
                        )
                        if index < model.webDAVBackups.count - 1 { Divider().opacity(0.5) }
                    }
                }
                .vergeCard(padding: 12, radius: 12)
            }
        }
    }

    private func localBackupsUpdated() {
        model.refreshLocalBackups()
    }

    private func backupRow(record: BackupRecord, remote: Bool, onRestore: @escaping () -> Void, onExport: (() -> Void)?, onDelete: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            IconTile(systemName: remote ? "icloud" : "archivebox", tint: remote ? .vergeAccent : .vergeTeal, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.filename)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(Format.dateTime(record.date))
                    if record.size > 0 {
                        Text("·")
                        Text(Format.bytes(record.size))
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Color.vergeTextTertiary)
            }
            Spacer(minLength: 8)
            Button(l10n.t("native.settings.verge.restore"), action: onRestore)
                .buttonStyle(.verge())
                .disabled(model.backupBusy)
            if let onExport {
                Button(l10n.t("native.common.export"), action: onExport)
                    .buttonStyle(.verge())
            }
            Button(l10n.t("native.settings.verge.deleteBackup"), action: onDelete)
                .buttonStyle(.verge(tint: .vergeDanger))
                .disabled(model.backupBusy)
        }
        .padding(.vertical, 6)
    }
}
