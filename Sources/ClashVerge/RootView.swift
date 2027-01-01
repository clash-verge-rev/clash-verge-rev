import AppKit
import SwiftUI
import ClashVergeCore

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .environmentObject(model)
                .environmentObject(l10n)
                .navigationSplitViewColumnWidth(min: 214, ideal: 228, max: 270)
        } detail: {
            ZStack(alignment: .topTrailing) {
                Color.vergeCanvas.ignoresSafeArea()
                pageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if let toast = model.toast {
                    ToastView(toast: toast)
                        .padding(.top, 12)
                        .padding(.trailing, 18)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(10)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    CoreToolbarStatus()
                    if model.isCoreRunning {
                        Button {
                            Task { await model.stopCore() }
                        } label: {
                            Image(systemName: "stop.fill")
                        }
                        .help(l10n.t("native.core.stop"))
                        .disabled(model.isCoreBusy || model.isApplyingConfig)
                    }
                    Button {
                        Task { _ = await model.restartCore() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help(l10n.t("native.core.restart"))
                    .disabled(model.currentProfile == nil || model.isCoreBusy || model.isApplyingConfig)
                }
            }
            .navigationTitle("")
            .background(
                WindowAccessor { window in
                    if window.identifier?.rawValue != "clashVergeMainWindow" {
                        window.identifier = NSUserInterfaceItemIdentifier("clashVergeMainWindow")
                        window.tabbingMode = .disallowed
                        window.minSize = NSSize(width: 1080, height: 700)
                        window.title = "Clash Verge"
                        window.isReleasedWhenClosed = false
                    }
                }
            )
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 1080, minHeight: 700)
        .tint(Color.vergeAccent)
        .preferredColorScheme(model.verge.themeMode.colorScheme)
        .onAppear {
            if model.verge.collapseNavbar { columnVisibility = .detailOnly }
            model.bootstrapInBackground()
        }
        .onChange(of: model.verge.collapseNavbar) { collapsed in
            withAnimation(.easeInOut(duration: 0.2)) {
                columnVisibility = collapsed ? .detailOnly : .all
            }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch model.currentPage {
        case .home: HomeView()
        case .proxies: ProxiesView()
        case .profiles: ProfilesView()
        case .connections: ConnectionsView()
        case .rules: RulesView()
        case .logs: LogsView()
        case .unlock: UnlockView()
        case .settings: SettingsView()
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 6)

            List(selection: Binding(
                get: { model.currentPage },
                set: { newValue in if let newValue { model.currentPage = newValue } }
            )) {
                Section {
                    ForEach(AppPage.allCases) { page in
                        Label {
                            Text(l10n.t(page.titleKey))
                                .font(.system(size: 13, weight: model.currentPage == page ? .semibold : .regular))
                        } icon: {
                            Image(systemName: page.systemImage)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(model.currentPage == page ? Color.vergeAccent : Color.vergeTextSecondary)
                                .frame(width: 20)
                        }
                        .tag(page)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider().opacity(0.7)
            VStack(spacing: 7) {
                SidebarToggleTile(
                    icon: "network",
                    title: l10n.t("native.home.systemProxy"),
                    isOn: model.verge.enableSystemProxy,
                    isLoading: model.isApplyingConfig
                ) {
                    Task { await model.setSystemProxy(!model.verge.enableSystemProxy) }
                }
                SidebarToggleTile(
                    icon: "lock.shield",
                    title: l10n.t("native.home.tunMode"),
                    isOn: model.verge.enableTunMode,
                    isLoading: model.isCoreBusy || model.isApplyingConfig
                ) {
                    Task { await model.setTunMode(!model.verge.enableTunMode) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 11)
        }
        .background(Color.vergeSidebar.opacity(0.55))
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            AppAssets.iconImage
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Clash Verge")
                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                HStack(spacing: 5) {
                    CoreStatusDot(state: model.coreStatus, size: 6)
                    Text(coreSubtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var coreSubtitle: String {
        switch model.coreState {
        case .running:
            return model.coreVersion.isEmpty ? l10n.t("native.core.running") : "mihomo \(model.coreVersion)"
        case .starting: return l10n.t("native.core.starting")
        case .stopping: return l10n.t("native.core.stopping")
        case .failed: return l10n.t("native.core.failed")
        case .stopped: return l10n.t("native.core.notRunning")
        }
    }
}

struct SidebarToggleTile: View {
    @EnvironmentObject private var tileL10n: Localization
    let icon: String
    let title: String
    let isOn: Bool
    var isLoading: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isOn ? Color.vergeAccent : Color.vergeTextSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.88))
                Spacer(minLength: 4)
                if isLoading {
                    ProgressView().controlSize(.mini).scaleEffect(0.7)
                } else {
                    ZStack(alignment: isOn ? .trailing : .leading) {
                        Capsule()
                            .fill(isOn ? Color.vergeAccent : Color.primary.opacity(0.16))
                            .frame(width: 28, height: 16)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 12, height: 12)
                            .padding(2)
                            .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                    }
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeFillSubtle))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .opacity(isLoading ? 0.7 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(tileL10n.t(isOn ? "shared.statuses.enabled" : "shared.statuses.disabled"))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Toolbar status

struct CoreToolbarStatus: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    var body: some View {
        Button {
            switch model.coreState {
            case .running:
                Task { await model.restartCore() }
            case .stopped, .failed:
                Task { await model.startCore(showErrors: true) }
            default:
                break
            }
        } label: {
            HStack(spacing: 6) {
                CoreStatusDot(state: model.coreStatus, size: 7)
                Text(statusText)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                if model.isApplyingConfig {
                    ProgressView().controlSize(.mini).scaleEffect(0.65)
                }
            }
        }
        .buttonStyle(.plain)
        .help(model.isCoreRunning ? l10n.t("native.core.restart") : l10n.t("native.core.start"))
        .disabled(model.isCoreBusy || model.isApplyingConfig || (model.currentProfile == nil && !model.isCoreRunning))
    }

    private var statusText: String {
        switch model.coreState {
        case .running: return "\(l10n.t("native.core.running")) · \(model.coreVersion)"
        case .starting: return l10n.t("native.core.starting")
        case .stopping: return l10n.t("native.core.stopping")
        case .failed: return l10n.t("native.core.failed")
        case .stopped: return l10n.t("native.core.notRunning")
        }
    }
}
