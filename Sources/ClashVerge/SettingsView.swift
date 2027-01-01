import AppKit
import SwiftUI
import ClashVergeCore

enum SettingsCategory: String, CaseIterable, Identifiable {
    case system, clash, basic, advanced
    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .system: return "native.settings.categories.system"
        case .clash: return "native.settings.categories.clash"
        case .basic: return "native.settings.categories.basic"
        case .advanced: return "native.settings.categories.advanced"
        }
    }

    var icon: String {
        switch self {
        case .system: return "gearshape.2"
        case .clash: return "bolt.horizontal.circle"
        case .basic: return "slider.horizontal.3"
        case .advanced: return "wrench.and.screwdriver"
        }
    }
}

enum SettingsSheet: String, Identifiable {
    case ports, external, webUI, dns, tun, systemProxy, theme, layout, misc, backup, runtimeConfig, networkInterfaces, tunnels
    var id: String { rawValue }
}

struct SettingsSearchEntry: Identifiable {
    var id: String { titleKey }
    let titleKey: String
    let category: SettingsCategory
    let icon: String
    let sheet: SettingsSheet?
    let keywords: String
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @State private var category: SettingsCategory = .system
    @State private var search = ""
    @State private var sheet: SettingsSheet?

    init() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let raw = env["CLASH_VERGE_SETTINGS_CATEGORY"], let value = SettingsCategory(rawValue: raw) {
            _category = State(initialValue: value)
        }
        if let raw = env["CLASH_VERGE_SETTINGS_SHEET"], let value = SettingsSheet(rawValue: raw) {
            _sheet = State(initialValue: value)
        }
        #endif
    }

    private var entries: [SettingsSearchEntry] {
        [
            .init(titleKey: "settings.sections.system.fields.autoLaunch", category: .system, icon: "power", sheet: nil, keywords: "login launch start"),
            .init(titleKey: "settings.sections.system.fields.silentStart", category: .system, icon: "bell.slash", sheet: nil, keywords: "silent background"),
            .init(titleKey: "native.settings.system.tunSettings", category: .system, icon: "lock.shield", sheet: .tun, keywords: "tun mode toggle vpn virtual nic stack mtu device route dns hijack"),
            .init(titleKey: "native.settings.system.proxySettings", category: .system, icon: "network", sheet: .systemProxy, keywords: "system proxy toggle host bypass"),
            .init(titleKey: "settings.sections.clash.form.fields.allowLan", category: .clash, icon: "wifi", sheet: nil, keywords: "lan local network"),
            .init(titleKey: "settings.sections.clash.form.fields.dnsOverwrite", category: .clash, icon: "globe", sheet: .dns, keywords: "dns fake-ip nameserver"),
            .init(titleKey: "settings.sections.clash.form.fields.ipv6", category: .clash, icon: "6.circle", sheet: nil, keywords: "ipv6"),
            .init(titleKey: "settings.sections.clash.form.fields.unifiedDelay", category: .clash, icon: "timer", sheet: nil, keywords: "unified delay"),
            .init(titleKey: "settings.sections.clash.form.fields.logLevel", category: .clash, icon: "text.alignleft", sheet: nil, keywords: "log level"),
            .init(titleKey: "settings.sections.clash.form.fields.portConfig", category: .clash, icon: "number", sheet: .ports, keywords: "port mixed socks http redir"),
            .init(titleKey: "native.settings.clash.external", category: .clash, icon: "server.rack", sheet: .external, keywords: "controller secret api external"),
            .init(titleKey: "native.settings.clash.webUI", category: .clash, icon: "safari", sheet: .webUI, keywords: "web ui dashboard url"),
            .init(titleKey: "settings.sections.clash.form.fields.clashCore", category: .clash, icon: "cpu", sheet: nil, keywords: "core mihomo alpha binary version"),
            .init(titleKey: "native.settings.clash.networkInterfaces", category: .clash, icon: "network", sheet: .networkInterfaces, keywords: "network interface mac address ip"),
            .init(titleKey: "native.settings.clash.tunnels", category: .clash, icon: "arrow.triangle.swap", sheet: .tunnels, keywords: "tunnel forwarding port"),
            .init(titleKey: "native.settings.clash.updateGeo", category: .clash, icon: "map", sheet: nil, keywords: "geo geoip geosite update"),
            .init(titleKey: "settings.components.verge.basic.fields.language", category: .basic, icon: "globe", sheet: nil, keywords: "language locale 语言"),
            .init(titleKey: "settings.components.verge.basic.fields.themeMode", category: .basic, icon: "circle.lefthalf.filled", sheet: nil, keywords: "theme dark light appearance"),
            .init(titleKey: "settings.components.verge.basic.fields.startPage", category: .basic, icon: "house", sheet: nil, keywords: "start page home"),
            .init(titleKey: "settings.components.verge.basic.fields.copyEnvType", category: .basic, icon: "terminal", sheet: nil, keywords: "env terminal shell bash fish nushell"),
            .init(titleKey: "settings.components.verge.basic.fields.startupScript", category: .basic, icon: "doc.badge.gearshape", sheet: nil, keywords: "startup script"),
            .init(titleKey: "native.settings.verge.theme", category: .basic, icon: "paintpalette", sheet: .theme, keywords: "theme accent color"),
            .init(titleKey: "native.settings.verge.layout", category: .basic, icon: "rectangle.3.group", sheet: .layout, keywords: "layout traffic graph memory columns tray speed sidebar"),
            .init(titleKey: "native.settings.verge.misc", category: .basic, icon: "ellipsis.circle", sheet: .misc, keywords: "misc latency timeout auto close update enhanced"),
            .init(titleKey: "native.settings.verge.backup", category: .basic, icon: "externaldrive", sheet: .backup, keywords: "backup restore webdav export import"),
            .init(titleKey: "settings.components.verge.advanced.fields.runtimeConfig", category: .advanced, icon: "doc.plaintext", sheet: .runtimeConfig, keywords: "runtime config yaml"),
            .init(titleKey: "settings.components.verge.advanced.fields.openConfDir", category: .advanced, icon: "folder", sheet: nil, keywords: "open config folder directory"),
            .init(titleKey: "settings.components.verge.advanced.fields.openCoreDir", category: .advanced, icon: "folder", sheet: nil, keywords: "open core folder directory"),
            .init(titleKey: "settings.components.verge.advanced.fields.openLogsDir", category: .advanced, icon: "folder", sheet: nil, keywords: "open logs folder"),
            .init(titleKey: "settings.components.verge.advanced.fields.checkUpdates", category: .advanced, icon: "arrow.triangle.2.circlepath", sheet: nil, keywords: "update version release"),
            .init(titleKey: "settings.components.verge.advanced.fields.exportDiagnostics", category: .advanced, icon: "stethoscope", sheet: nil, keywords: "diagnostics export report"),
            .init(titleKey: "settings.components.verge.advanced.fields.exit", category: .advanced, icon: "rectangle.portrait.and.arrow.right", sheet: nil, keywords: "exit quit"),
            .init(titleKey: "settings.components.verge.advanced.fields.backupSetting", category: .advanced, icon: "externaldrive", sheet: .backup, keywords: "backup webdav local"),
        ]
    }

    private var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var searchResults: [SettingsSearchEntry] {
        let query = trimmedSearch.lowercased()
        guard !query.isEmpty else { return [] }
        return entries.filter { entry in
            let title = l10n.t(entry.titleKey).lowercased()
            return title.contains(query) || entry.keywords.lowercased().contains(query) || entry.titleKey.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(l10n.t("settings.page.title")) {
                SearchField(text: $search, placeholder: l10n.t("native.settings.search"), width: 230)
                Button {
                    NSWorkspace.shared.open(URL(string: "https://clash-verge-rev.github.io/index.html")!)
                } label: {
                    Image(systemName: "questionmark.circle")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.verge())
                .help(l10n.t("settings.page.actions.manual"))
                Button {
                    NSWorkspace.shared.open(URL(string: "https://github.com/clash-verge-rev/clash-verge-rev")!)
                } label: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.verge())
                .help(l10n.t("settings.page.actions.github"))
            }

            if case .failed(let message) = model.coreState, model.corePath.isEmpty {
                HStack(spacing: 10) {
                    IconTile(systemName: "shippingbox", tint: .vergeWarning, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.t("native.core.missing.title"))
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(message)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.vergeTextSecondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button(l10n.t("native.core.chooseBinary")) {
                        Task { await model.chooseCoreBinary() }
                    }
                    .buttonStyle(.verge(prominent: true))
                }
                .vergeCard(padding: 12, radius: 12)
            }

            HStack(alignment: .top, spacing: 14) {
                categorySidebar
                    .frame(width: 194)
                if !trimmedSearch.isEmpty {
                    searchResultsView
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            detailContent
                        }
                        .padding(.bottom, 24)
                        .frame(maxWidth: 940, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.vergeCanvas)
        .sheet(item: $sheet) { sheet in
            SettingsSheetHost(sheet: sheet)
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .onAppear {
            consumeCommandRequest()
        }
        .onChange(of: model.commandRequest) { _ in
            consumeCommandRequest()
        }
    }

    private func consumeCommandRequest() {
        guard let request = model.commandRequest else { return }
        switch request.kind {
        case .showBackup:
            sheet = .backup
            model.commandRequest = nil
        case .importProfile, .showRuntimeConfig:
            break
        }
    }

    private var categorySidebar: some View {
        VStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { item in
                Button {
                    category = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(category == item ? Color.vergeAccent : Color.vergeTextSecondary)
                            .frame(width: 18)
                        Text(l10n.t(item.titleKey))
                            .font(.system(size: 12.5, weight: category == item ? .semibold : .regular))
                            .foregroundStyle(category == item ? Color.primary : Color.vergeTextSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(category == item ? Color.vergeAccent.opacity(0.12) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.vergeCard))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
    }

    private var searchResultsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(l10n.t("settings.search.results"), trailing: "\(searchResults.count)")
                if searchResults.isEmpty {
                    EmptyStateView(icon: "magnifyingglass", title: l10n.t("native.settings.noResults"), description: l10n.t("settings.search.empty"))
                        .frame(minHeight: 260)
                        .vergeCard()
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(searchResults.enumerated()), id: \.element.id) { index, entry in
                            Button {
                                category = entry.category
                                search = ""
                                if let target = entry.sheet { sheet = target }
                            } label: {
                                HStack(spacing: 10) {
                                    IconTile(systemName: entry.icon, size: 28)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(l10n.t(entry.titleKey))
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(Color.primary)
                                        Text(l10n.t(entry.category.titleKey))
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.vergeTextTertiary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Color.vergeTextTertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if index < searchResults.count - 1 { Divider().opacity(0.55).padding(.leading, 52) }
                        }
                    }
                    .vergeCard(padding: 0)
                }
            }
            .frame(maxWidth: 940, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch category {
        case .system: systemSettings
        case .clash: clashSettings
        case .basic: basicSettings
        case .advanced: advancedSettings
        }
    }

    // MARK: Helpers

    private func settingsCard<Content: View>(_ title: String, icon: String, tint: Color = .vergeAccent, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(systemName: icon, tint: tint, size: 26)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
            }
            .padding(.bottom, 3)
            content()
        }
        .vergeCard(padding: 15)
    }

    private func vergeBoolBinding(_ keyPath: WritableKeyPath<VergeConfig, Bool>, restart: Bool = false) -> Binding<Bool> {
        Binding(
            get: { model.verge[keyPath: keyPath] },
            set: { value in model.setVerge(keyPath, value, restart: restart) }
        )
    }

    private func actionBinding(get: @escaping () -> Bool, action: @escaping (Bool) -> Void) -> Binding<Bool> {
        Binding(get: get, set: { value in action(value) })
    }

    private func switchToggle(_ binding: Binding<Bool>, label: String, disabled: Bool = false) -> some View {
        Toggle(label, isOn: binding)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(.vergeAccent)
            .disabled(disabled)
            .accessibilityLabel(label)
    }

    private func menuPicker<T: Hashable, Content: View>(selection: Binding<T>, @ViewBuilder content: () -> Content) -> some View {
        Picker("", selection: selection) { content() }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(minWidth: 130)
    }

    private func chevronButton(title: String, subtitle: String? = nil, icon: String, tint: Color = .vergeAccent, divider: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingRow(title: title, subtitle: subtitle, icon: icon, iconTint: tint, showDivider: divider) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.vergeTextTertiary)
                    .frame(width: 18)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: System

    private var systemSettings: some View {
        VStack(spacing: 14) {
            settingsCard(l10n.t("settings.sections.system.title"), icon: "gearshape.2", tint: .vergeAccent) {
                SettingRow(title: l10n.t("settings.sections.system.toggles.systemProxy"), subtitle: l10n.t("settings.sections.proxyControl.tooltips.systemProxy"), icon: "network", iconTint: .vergeAccent) {
                    switchToggle(actionBinding(get: { model.verge.enableSystemProxy }, action: { value in Task { await model.setSystemProxy(value) } }), label: l10n.t("settings.sections.system.toggles.systemProxy"), disabled: model.isApplyingConfig || (!model.isCoreRunning && !model.verge.enableSystemProxy))
                }
                SettingRow(title: l10n.t("settings.sections.system.toggles.tunMode"), subtitle: l10n.t("settings.sections.proxyControl.tooltips.tunMode"), icon: "lock.shield", iconTint: .vergePurple) {
                    if model.isCoreBusy || model.isApplyingConfig {
                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                    } else {
                        switchToggle(actionBinding(get: { model.verge.enableTunMode }, action: { value in Task { await model.setTunMode(value) } }), label: l10n.t("settings.sections.system.toggles.tunMode"), disabled: !model.isCoreRunning && !model.verge.enableTunMode || model.isApplyingConfig)
                    }
                }
                SettingRow(title: l10n.t("settings.sections.system.fields.autoLaunch"), icon: "power", iconTint: .vergeSuccess) {
                    switchToggle(actionBinding(get: { model.launchAtLoginEnabled }, action: { value in Task { await model.setAutoLaunch(value) } }), label: l10n.t("settings.sections.system.fields.autoLaunch"))
                }
                SettingRow(title: l10n.t("settings.sections.system.fields.silentStart"), subtitle: l10n.t("settings.sections.system.tooltips.silentStart"), icon: "bell.slash", iconTint: .vergeTextSecondary, showDivider: false) {
                    switchToggle(vergeBoolBinding(\.enableSilentStart), label: l10n.t("settings.sections.system.fields.silentStart"))
                }
            }
            settingsCard(l10n.t("native.settings.system.proxySettings"), icon: "network", tint: .vergeTeal) {
                if let status = model.systemProxyStatus {
                    InfoRow(label: l10n.t("settings.modals.sysproxy.fieldsets.currentStatus"), value: "\(status.enabled ? l10n.t("shared.statuses.enabled") : l10n.t("shared.statuses.disabled"))\(status.enabled ? " · \(status.host):\(status.port)" : "")")
                    InfoRow(label: l10n.t("settings.modals.sysproxy.fields.serverAddr"), value: "\(model.verge.proxyHost):\(model.clash.mixedPort)")
                }
                chevronButton(title: l10n.t("native.settings.system.proxySettings"), subtitle: l10n.t("settings.modals.sysproxy.fields.proxyBypass"), icon: "slider.horizontal.3", tint: .vergeTeal, action: { sheet = .systemProxy })
                chevronButton(title: l10n.t("native.settings.system.tunSettings"), subtitle: "\(l10n.t("settings.modals.tun.fields.stack")): \(model.clash.tunStack)", icon: "lock.shield", tint: .vergePurple, divider: false, action: { sheet = .tun })
            }
        }
    }

    // MARK: Clash

    private var clashSettings: some View {
        VStack(spacing: 14) {
            settingsCard(l10n.t("settings.sections.clash.title"), icon: "bolt.horizontal.circle", tint: .vergeAccent) {
                SettingRow(title: l10n.t("settings.sections.clash.form.fields.allowLan"), subtitle: l10n.t("settings.sections.clash.form.tooltips.networkInterface"), icon: "wifi", iconTint: .vergeAccent) {
                    switchToggle(actionBinding(get: { model.clash.allowLan }, action: { value in Task { await model.setClashRuntimeBool("allow-lan", value) } }), label: l10n.t("settings.sections.clash.form.fields.allowLan"), disabled: model.isApplyingConfig)
                }
                SettingRow(title: l10n.t("settings.sections.clash.form.fields.dnsOverwrite"), subtitle: l10n.t("settings.modals.dns.dialog.profileScope"), icon: "globe", iconTint: .vergeTeal) {
                    HStack(spacing: 8) {
                        Button {
                            sheet = .dns
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.vergeTextSecondary)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.verge())
                        .help(l10n.t("native.settings.clash.dnsEditor"))
                        switchToggle(actionBinding(get: { model.activeDNSOverride }, action: { value in Task { _ = await model.toggleDNSOverride(value) } }), label: l10n.t("settings.sections.clash.form.fields.dnsOverwrite"), disabled: model.currentProfile == nil || model.isApplyingConfig)
                    }
                }
                SettingRow(title: l10n.t("settings.sections.clash.form.fields.ipv6"), icon: "6.circle", iconTint: .vergePurple) {
                    switchToggle(actionBinding(get: { model.clash.ipv6 }, action: { value in Task { await model.setClashRuntimeBool("ipv6", value) } }), label: l10n.t("settings.sections.clash.form.fields.ipv6"))
                }
                SettingRow(title: l10n.t("settings.sections.clash.form.fields.unifiedDelay"), subtitle: l10n.t("settings.sections.clash.form.tooltips.unifiedDelay"), icon: "timer", iconTint: .vergeWarning) {
                    switchToggle(actionBinding(get: { model.clash.unifiedDelay }, action: { value in Task { await model.setClashRuntimeBool("unified-delay", value) } }), label: l10n.t("settings.sections.clash.form.fields.unifiedDelay"))
                }
                SettingRow(title: l10n.t("settings.sections.clash.form.fields.logLevel"), icon: "text.alignleft", iconTint: .vergeTextSecondary, showDivider: false) {
                    menuPicker(selection: Binding(
                        get: { model.clash.logLevel },
                        set: { value in Task { await model.setRuntimeLogLevel(value) } }
                    )) {
                        ForEach(["debug", "info", "warning", "error", "silent"], id: \.self) { level in
                            Text(l10n.t("settings.sections.clash.form.options.logLevel.\(level)")).tag(level)
                        }
                    }
                }
            }

            settingsCard(l10n.t("native.settings.clash.portConfig"), icon: "number", tint: .vergeTeal) {
                chevronButton(title: l10n.t("native.settings.clash.portConfig"), subtitle: "\(l10n.t("native.settings.verge.portMixed")): \(model.clash.mixedPort)", icon: "number", tint: .vergeTeal, divider: true, action: { sheet = .ports })
                chevronButton(title: l10n.t("native.settings.clash.external"), subtitle: model.verge.enableExternalController ? l10n.t("shared.statuses.enabled") : l10n.t("shared.statuses.disabled"), icon: "server.rack", tint: .vergePurple, divider: true, action: { sheet = .external })
                chevronButton(title: l10n.t("native.settings.clash.webUI"), subtitle: model.verge.webUIList.isEmpty ? l10n.t("native.profiles.empty.title") : "\(model.verge.webUIList.count)", icon: "safari", tint: .vergeAccent, divider: true, action: { sheet = .webUI })
                chevronButton(title: l10n.t("native.settings.clash.networkInterfaces"), subtitle: "\(model.networkInterfaces.count)", icon: "network", tint: .vergeTeal, divider: true, action: {
                    model.refreshSystemInfo()
                    sheet = .networkInterfaces
                })
                chevronButton(title: l10n.t("native.settings.clash.tunnels"), subtitle: tunnelsSummary, icon: "arrow.triangle.swap", tint: .vergeWarning, divider: true, action: { sheet = .tunnels })
                Button {
                    Task { await model.updateGeoData() }
                } label: {
                    SettingRow(title: l10n.t("native.settings.clash.updateGeo"), icon: "map", iconTint: .vergeSuccess, showDivider: false) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.vergeAccent)
                            .frame(width: 22)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.isCoreRunning)
            }

            settingsCard(l10n.t("native.settings.clash.core"), icon: "cpu", tint: .vergePurple) {
                SettingRow(title: l10n.t("native.settings.clash.core"), subtitle: l10n.t("native.core.installHint"), icon: "cpu", iconTint: .vergePurple, showDivider: true) {
                    menuPicker(selection: Binding(
                        get: { model.verge.clashCore },
                        set: { value in Task { await model.setCoreVariant(value) } }
                    )) {
                        Text(l10n.t("settings.modals.clashCore.variants.release")).tag("verge-mihomo")
                        Text(l10n.t("settings.modals.clashCore.variants.alpha")).tag("verge-mihomo-alpha")
                    }
                    .disabled(model.isCoreBusy)
                }
                InfoRow(label: l10n.t("native.home.coreVersion"), value: model.coreVersion.isEmpty ? "—" : "mihomo \(model.coreVersion)", monospaced: true)
                InfoRow(label: l10n.t("native.settings.verge.corePath"), value: model.corePath.isEmpty ? l10n.t("native.settings.verge.notFound") : model.corePath, monospaced: true)
                HStack {
                    Spacer()
                    Button(l10n.t("native.settings.verge.chooseCore")) {
                        Task { await model.chooseCoreBinary() }
                    }
                    .buttonStyle(.verge())
                }
            }
        }
    }

    private var tunnelsSummary: String {
        let count = model.clash.mapping["tunnels"]?.arrayValue?.count ?? 0
        return count == 0 ? l10n.t("native.settings.verge.tunnelEmpty") : "\(count)"
    }

    // MARK: Verge basic

    private var basicSettings: some View {
        VStack(spacing: 14) {
            settingsCard(l10n.t("settings.components.verge.basic.title"), icon: "slider.horizontal.3", tint: .vergeAccent) {
                SettingRow(title: l10n.t("settings.components.verge.basic.fields.language"), icon: "globe", iconTint: .vergeTeal) {
                    menuPicker(selection: Binding(
                        get: { model.verge.language },
                        set: { value in model.setVerge(\.language, value) }
                    )) {
                        ForEach(Localization.supportedLanguages) { language in
                            Text(language.label).tag(language.code)
                        }
                    }
                }
                SettingRow(title: l10n.t("settings.components.verge.basic.fields.themeMode"), icon: "circle.lefthalf.filled", iconTint: .vergePurple) {
                    HStack(spacing: 4) {
                        ForEach(ThemeMode.allCases) { mode in
                            Button {
                                model.setVerge(\.themeMode, mode)
                            } label: {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(model.verge.themeMode == mode ? Color.vergeAccent : Color.vergeTextSecondary)
                                    .frame(width: 28, height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(model.verge.themeMode == mode ? Color.vergeAccent.opacity(0.13) : Color.vergeFillSubtle)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(l10n.t(mode.titleKey))
                        }
                    }
                }
                SettingRow(title: l10n.t("settings.components.verge.basic.fields.startPage"), icon: "house", iconTint: .vergeAccent) {
                    menuPicker(selection: Binding(
                        get: { AppPage.page(forPath: model.verge.startPage) },
                        set: { page in model.setVerge(\.startPage, page.path) }
                    )) {
                        ForEach(AppPage.allCases) { page in
                            Text(l10n.t(page.titleKey)).tag(page)
                        }
                    }
                }
                SettingRow(title: l10n.t("settings.components.verge.basic.fields.copyEnvType"), icon: "terminal", iconTint: .vergeTextSecondary) {
                    HStack(spacing: 7) {
                        menuPicker(selection: Binding(
                            get: { model.verge.envType },
                            set: { value in model.setVerge(\.envType, value) }
                        )) {
                            Text("Bash").tag("bash")
                            Text("Fish").tag("fish")
                            Text("Nushell").tag("nushell")
                        }
                        Button {
                            model.copyEnvironmentExport()
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.verge())
                    }
                }
                SettingRow(title: l10n.t("settings.components.verge.basic.fields.startupScript"), icon: "doc.badge.gearshape", iconTint: .vergeWarning, showDivider: false) {
                    HStack(spacing: 7) {
                        Text(model.verge.startupScript.isEmpty ? l10n.t("native.common.none") : URL(fileURLWithPath: model.verge.startupScript).lastPathComponent)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.vergeTextSecondary)
                            .lineLimit(1)
                            .frame(maxWidth: 150, alignment: .trailing)
                        Button(l10n.t("native.common.choose")) {
                            if let url = Panels.chooseFile(title: l10n.t("native.settings.verge.chooseScript"), allowedExtensions: ["sh", "command"]) {
                                model.setVerge(\.startupScript, url.path)
                            }
                        }
                        .buttonStyle(.verge())
                        if !model.verge.startupScript.isEmpty {
                            Button {
                                model.setVerge(\.startupScript, "")
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.verge())
                        }
                    }
                }
            }

            settingsCard(l10n.t("native.settings.categories.basic"), icon: "rectangle.3.group", tint: .vergeTeal) {
                chevronButton(title: l10n.t("native.settings.verge.theme"), subtitle: l10n.t("settings.components.verge.theme.title"), icon: "paintpalette", tint: .vergeAccent, divider: true, action: { sheet = .theme })
                chevronButton(title: l10n.t("native.settings.verge.layout"), subtitle: l10n.t("settings.components.verge.layout.title"), icon: "rectangle.3.group", tint: .vergeTeal, divider: true, action: { sheet = .layout })
                chevronButton(title: l10n.t("native.settings.verge.misc"), subtitle: l10n.t("settings.modals.misc.title"), icon: "ellipsis.circle", tint: .vergePurple, divider: true, action: { sheet = .misc })
                chevronButton(title: l10n.t("native.settings.verge.backup"), subtitle: l10n.t("settings.modals.backup.title"), icon: "externaldrive", tint: .vergeWarning, divider: false, action: { sheet = .backup })
            }
        }
    }

    // MARK: Verge advanced

    private var advancedSettings: some View {
        VStack(spacing: 14) {
            if let info = model.updateInfo {
                HStack(spacing: 11) {
                    IconTile(systemName: "sparkles", tint: .vergeAccent, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.t("native.settings.verge.updateAvailable", ["version": info.version]))
                            .font(.system(size: 13, weight: .semibold))
                        Text(info.name)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.vergeTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(l10n.t("native.settings.verge.openRelease")) { model.openReleasePage() }
                        .buttonStyle(.verge(prominent: true))
                }
                .vergeCard(padding: 13)
            }

            settingsCard(l10n.t("settings.components.verge.advanced.title"), icon: "wrench.and.screwdriver", tint: .vergeTextSecondary) {
                chevronButton(title: l10n.t("native.settings.verge.backup"), subtitle: l10n.t("settings.components.verge.advanced.tooltips.backupInfo"), icon: "externaldrive", tint: .vergeWarning, divider: true, action: { sheet = .backup })
                chevronButton(title: l10n.t("settings.components.verge.advanced.fields.runtimeConfig"), subtitle: model.paths.runtimeConfigFile.path, icon: "doc.plaintext", tint: .vergeAccent, divider: true, action: { sheet = .runtimeConfig })
                chevronButton(title: l10n.t("settings.components.verge.advanced.fields.openConfDir"), subtitle: l10n.t("settings.components.verge.advanced.tooltips.openConfDir"), icon: "folder", tint: .vergeAccent, divider: true, action: { model.openDirectory(model.paths.home) })
                chevronButton(title: l10n.t("settings.components.verge.advanced.fields.openCoreDir"), icon: "folder", tint: .vergeTeal, divider: true, action: { model.openDirectory(model.paths.coreDirectory) })
                chevronButton(title: l10n.t("settings.components.verge.advanced.fields.openLogsDir"), icon: "folder", tint: .vergePurple, divider: true, action: { model.openDirectory(model.paths.logsDirectory) })

                Button {
                    Task { await model.checkForUpdates() }
                } label: {
                    SettingRow(title: l10n.t("settings.components.verge.advanced.fields.checkUpdates"), subtitle: model.lastUpdateCheck.map { Format.relative($0) }, icon: "arrow.triangle.2.circlepath", iconTint: .vergeSuccess) {
                        if model.isCheckingUpdate {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.vergeTextTertiary)
                                .frame(width: 18)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                SettingRow(title: l10n.t("settings.components.verge.advanced.fields.exportDiagnostics"), icon: "stethoscope", iconTint: .vergePurple) {
                    HStack(spacing: 7) {
                        Button {
                            model.copyDiagnostics()
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.verge())
                        .help(l10n.t("native.common.copy"))
                        Button(l10n.t("native.common.export")) {
                            model.exportDiagnostics()
                        }
                        .buttonStyle(.verge())
                    }
                }

                SettingRow(title: l10n.t("native.settings.verge.lightweightTitle"), subtitle: l10n.t("native.settings.verge.lightweightDescription"), icon: "menubar.rectangle", iconTint: .vergeTeal) {
                    EmptyView()
                }

                HStack(spacing: 10) {
                    IconTile(systemName: "info.circle", tint: .vergeTextSecondary, size: 28)
                    Text(l10n.t("settings.components.verge.advanced.fields.vergeVersion"))
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text("v\(ClashDefaults.appVersion)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.vergeTextSecondary)
                    Button {
                        model.copyToClipboard("v\(ClashDefaults.appVersion)", toast: l10n.t("settings.components.verge.advanced.notifications.versionCopied"))
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.verge())
                }
                .padding(.vertical, 10)

                Divider().opacity(0.55)
                HStack {
                    IconTile(systemName: "rectangle.portrait.and.arrow.right", tint: .vergeDanger, size: 28)
                    Text(l10n.t("settings.components.verge.advanced.fields.exit"))
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button(l10n.t("settings.components.verge.advanced.fields.exit")) {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(.verge(prominent: true, tint: .vergeDanger))
                }
                .padding(.top, 9)
            }
        }
    }
}

// MARK: - Sheet host

struct SettingsSheetHost: View {
    let sheet: SettingsSheet

    var body: some View {
        switch sheet {
        case .ports: PortSettingsSheet()
        case .external: ExternalControllerSheet()
        case .webUI: WebUISheet()
        case .dns: DNSSettingsSheet()
        case .tun: TunSettingsSheet()
        case .systemProxy: SystemProxySettingsSheet()
        case .theme: ThemeSettingsSheet()
        case .layout: LayoutSettingsSheet()
        case .misc: MiscSettingsSheet()
        case .backup: BackupSettingsSheet()
        case .runtimeConfig: RuntimeConfigSheet()
        case .networkInterfaces: NetworkInterfacesSheet()
        case .tunnels: TunnelsSheet()
        }
    }
}
