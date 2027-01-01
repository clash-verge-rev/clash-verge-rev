import AppKit
import SwiftUI
import ClashVergeCore

@main
struct ClashVergeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var l10n = Localization.shared

    var body: some Scene {
        Window("Clash Verge", id: "main") {
            RootView()
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .defaultSize(width: 1260, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            AppCommands(model: model, l10n: l10n)
        }

        MenuBarExtra {
            MenuBarMenuView()
                .environmentObject(model)
                .environmentObject(l10n)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    private var symbol: String {
        switch model.coreState {
        case .failed: return "exclamationmark.shield"
        case .starting, .stopping: return "shield.lefthalf.filled"
        case .running:
            if model.verge.enableTunMode { return "shield.checkered" }
            if model.verge.enableSystemProxy { return "network.badge.shield.half.filled" }
            return "shield.lefthalf.filled"
        case .stopped: return "shield.slash"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            if model.verge.enableTraySpeed, model.isCoreRunning {
                Text("↑\(Format.menuBarSpeed(model.traffic.upload)) ↓\(Format.menuBarSpeed(model.traffic.download))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
            }
        }
    }
}

struct MenuBarMenuView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.openWindow) private var openWindow

    private func showWindow(page: AppPage? = nil) {
        if let page { model.currentPage = page }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        model.activateMainWindow()
    }

    var body: some View {
        Text(model.currentProfile?.name ?? l10n.t("native.menu.noProfile"))
        Text(coreStatusLine)
        Divider()

        Menu(l10n.t("native.menu.mode")) {
            ForEach(ClashMode.allCases) { mode in
                Button {
                    Task { await model.switchMode(mode) }
                } label: {
                    if model.proxyMode == mode {
                        Label(l10n.t(mode.titleKey), systemImage: "checkmark")
                    } else {
                        Text(l10n.t(mode.titleKey))
                    }
                }
                .disabled(!model.isCoreRunning)
            }
        }
        Toggle(l10n.t("native.menu.systemProxy"), isOn: Binding(
            get: { model.verge.enableSystemProxy },
            set: { value in Task { await model.setSystemProxy(value) } }
        ))
        .disabled((!model.isCoreRunning && !model.verge.enableSystemProxy) || model.isApplyingConfig)
        Toggle(l10n.t("native.menu.tunMode"), isOn: Binding(
            get: { model.verge.enableTunMode },
            set: { value in Task { await model.setTunMode(value) } }
        ))
        .disabled(model.isCoreBusy || model.isApplyingConfig)

        Divider()
        Menu(l10n.t("native.menu.profiles")) {
            let users = model.profiles.userProfiles
            if users.isEmpty {
                Text(l10n.t("native.menu.noProfile"))
            } else {
                ForEach(users) { profile in
                    Button {
                        Task { await model.activateProfile(uid: profile.uid) }
                    } label: {
                        if model.profiles.current == profile.uid {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                    .disabled(model.isSwitchingProfile)
                }
            }
        }
        Button(l10n.t("native.menu.testDelays")) {
            Task { await model.testAllProxies() }
        }
        .disabled(!model.isCoreRunning)
        Button(l10n.t("native.core.stop")) {
            Task { await model.stopCore() }
        }
        .disabled(!model.isCoreRunning || model.isCoreBusy || model.isApplyingConfig)

        Divider()
        Toggle(l10n.t("native.menu.trafficSpeed"), isOn: Binding(
            get: { model.verge.enableTraySpeed },
            set: { value in model.setVerge(\.enableTraySpeed, value) }
        ))

        Divider()
        Button(l10n.t("native.menu.show")) {
            showWindow()
        }
        .keyboardShortcut("o", modifiers: [.command, .shift])
        Button(l10n.t("native.menu.settings")) {
            showWindow(page: .settings)
        }
        Divider()
        Button(l10n.t("native.menu.quit")) {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var coreStatusLine: String {
        switch model.coreState {
        case .running:
            return "\(l10n.t("native.core.running")) · mihomo \(model.coreVersion)"
        case .starting: return l10n.t("native.core.starting")
        case .stopping: return l10n.t("native.core.stopping")
        case .failed: return l10n.t("native.core.failed")
        case .stopped: return l10n.t("native.core.notRunning")
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel
    @ObservedObject var l10n: Localization
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(l10n.t("native.profiles.importUrl")) {
                model.currentPage = .profiles
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                model.activateMainWindow()
                model.commandRequest = CommandRequest(kind: .importProfile)
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            Button(l10n.t("profiles.page.actions.updateAll")) {
                Task { await model.updateAllProfiles() }
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(model.isUpdatingAllProfiles || model.profiles.userProfiles.isEmpty)
        }

        CommandGroup(replacing: .appSettings) {
            Button(l10n.t("native.menu.settings")) {
                model.currentPage = .settings
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                model.activateMainWindow()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(after: .appInfo) {
            Divider()
            Button(l10n.t("native.core.restart")) {
                Task { _ = await model.restartCore() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.currentProfile == nil || model.isCoreBusy || model.isApplyingConfig)
            Button(l10n.t("native.core.stop")) {
                Task { await model.stopCore() }
            }
            .disabled(!model.isCoreRunning || model.isCoreBusy || model.isApplyingConfig)
            Button(l10n.t("shared.actions.refresh")) {
                Task {
                    await model.refreshProxies()
                    await model.refreshRules()
                    await model.refreshConnectionSnapshot()
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!model.isCoreRunning)
            Divider()
            Button(l10n.t("settings.components.verge.advanced.fields.checkUpdates")) {
                Task { await model.checkForUpdates() }
            }
        }

        CommandMenu(l10n.t("native.menu.mode")) {
            ForEach(ClashMode.allCases) { mode in
                Button {
                    Task { await model.switchMode(mode) }
                } label: {
                    if model.proxyMode == mode {
                        Label(l10n.t(mode.titleKey), systemImage: "checkmark")
                    } else {
                        Text(l10n.t(mode.titleKey))
                    }
                }
                .disabled(!model.isCoreRunning || model.isApplyingConfig)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let silent = AppModel.shared.verge.enableSilentStart
        if silent {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                for window in NSApp.windows where !(window is NSPanel) && window.canBecomeMain {
                    window.orderOut(nil)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            Task { @MainActor in AppModel.shared.activateMainWindow() }
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            AppModel.shared.handleOpenURLs(urls)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminating { return .terminateLater }
        terminating = true
        Task { @MainActor in
            await AppModel.shared.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct WindowAccessor: NSViewRepresentable {
    var onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.identifier = NSUserInterfaceItemIdentifier("clashVergeMainWindow")
                window.tabbingMode = .disallowed
                window.minSize = NSSize(width: 1080, height: 700)
                window.title = "Clash Verge"
                window.isReleasedWhenClosed = false
            }
        }
        return view
    }

    // Window setup happens once in makeNSView; telemetry updates never need to re-run it.
    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension AppModel {
    func activateMainWindow() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "clashVergeMainWindow" }) {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func handleOpenURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        currentPage = .profiles
        activateMainWindow()
        // Process one URL at a time so a multi-file drop is never silently discarded.
        Task { @MainActor [weak self] in
            guard let self else { return }
            for url in urls {
                if url.isFileURL {
                    _ = await self.importLocalProfile(from: url)
                } else if let link = DeepLinkParser.parse(url) {
                    _ = await self.importRemoteProfile(url: link.subscriptionURL, name: link.name, useClashProxy: false)
                } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                    _ = await self.importRemoteProfile(url: url.absoluteString)
                }
            }
        }
    }
}
