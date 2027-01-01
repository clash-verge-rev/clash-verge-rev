import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import ClashVergeCore

// MARK: - Profiles page

struct ProfilesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @State private var showImportSheet = false
    @State private var showCreateLocalSheet = false
    @State private var showRuntimeSheet = false
    @State private var editorContext: ProfileEditorContext?
    @State private var qrItem: ProfileItem?
    @State private var deleteItem: ProfileItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(l10n.t("profiles.page.title")) {
                    if model.isApplyingConfig || model.isSwitchingProfile {
                        ProgressView().controlSize(.mini).scaleEffect(0.78)
                    }
                    Button {
                        Task { await model.updateAllProfiles() }
                    } label: {
                        if model.isUpdatingAllProfiles {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini).scaleEffect(0.7)
                                Text(l10n.t("profiles.page.actions.updateAll"))
                            }
                        } else {
                            Label(l10n.t("profiles.page.actions.updateAll"), systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(.verge())
                    .disabled(model.isUpdatingAllProfiles || model.profiles.userProfiles.filter { $0.type == .remote }.isEmpty)

                    Menu {
                        moreMenu
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.vergeTextSecondary)
                            .frame(width: 30, height: 30)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(l10n.t("native.common.update"))

                    Button {
                        showImportSheet = true
                    } label: {
                        Label(l10n.t("native.profiles.importUrl"), systemImage: "plus")
                    }
                    .buttonStyle(.verge(prominent: true))
                }

                if case .failed(let message) = model.coreState {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.vergeWarning)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(l10n.t("native.core.failed"))
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(message)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.vergeTextSecondary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button(l10n.t("native.core.chooseBinary")) {
                            Task { await model.chooseCoreBinary() }
                        }
                        .buttonStyle(.verge())
                        if model.currentProfile != nil {
                            Button(l10n.t("native.core.restart")) {
                                Task { await model.restartCore() }
                            }
                            .buttonStyle(.verge(prominent: true))
                            .disabled(model.isCoreBusy)
                        }
                    }
                    .vergeCard(padding: 12, radius: 12)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.vergeWarning.opacity(0.25), lineWidth: 1))
                }

                if let updateInfo = model.updateInfo {
                    HStack(spacing: 10) {
                        IconTile(systemName: "sparkles", tint: .vergeAccent, size: 28)
                        Text(l10n.t("native.settings.verge.updateAvailable", ["version": updateInfo.version]))
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Button(l10n.t("native.settings.verge.openRelease")) { model.openReleasePage() }
                            .buttonStyle(.verge())
                    }
                    .vergeCard(padding: 11, radius: 12)
                }

                if model.profiles.userProfiles.isEmpty {
                    EmptyStateView(
                        icon: "doc.on.doc",
                        title: l10n.t("native.profiles.empty.title"),
                        description: l10n.t("native.profiles.empty.description")
                    ) {
                        HStack(spacing: 9) {
                            Button(l10n.t("native.profiles.importUrl")) { showImportSheet = true }
                                .buttonStyle(.verge(prominent: true))
                            Button(l10n.t("native.profiles.importLocal")) { importLocalFile() }
                                .buttonStyle(.verge())
                            Button(l10n.t("native.profiles.createLocal")) { showCreateLocalSheet = true }
                                .buttonStyle(.verge())
                        }
                    }
                    .frame(minHeight: 420)
                    .vergeCard(padding: 10)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 370, maximum: 620), spacing: 14)], spacing: 14) {
                        ForEach(model.profiles.userProfiles) { profile in
                            let index = model.profiles.userProfiles.firstIndex(where: { $0.uid == profile.uid }) ?? 0
                            ProfileCardView(
                                profile: profile,
                                isActive: model.profiles.current == profile.uid,
                                canMoveUp: index > 0,
                                canMoveDown: index < model.profiles.userProfiles.count - 1,
                                onEdit: { tab in openEditor(profile: profile, tab: tab) },
                                onQR: { qrItem = profile },
                                onDelete: { deleteItem = profile },
                                onMoveUp: { Task { await model.moveProfile(uid: profile.uid, direction: -1) } },
                                onMoveDown: { Task { await model.moveProfile(uid: profile.uid, direction: 1) } }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: 1400)
            .frame(maxWidth: .infinity)
        }
        .background(Color.vergeCanvas)
        .sheet(isPresented: $showImportSheet) {
            ImportProfileSheet()
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .sheet(isPresented: $showCreateLocalSheet) {
            CreateLocalProfileSheet()
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .sheet(isPresented: $showRuntimeSheet) {
            RuntimeConfigSheet()
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .sheet(item: $editorContext) { context in
            ProfileEditorSheet(context: context)
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .sheet(item: $qrItem) { item in
            QRCodeSheet(item: item)
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .confirmationDialog(
            l10n.t("native.profiles.deleteConfirm"),
            isPresented: Binding(get: { deleteItem != nil }, set: { if !$0 { deleteItem = nil } }),
            titleVisibility: .visible,
            presenting: deleteItem
        ) { item in
            Button(l10n.t("shared.actions.delete"), role: .destructive) {
                deleteItem = nil
                Task { await model.deleteProfile(uid: item.uid) }
            }
            Button(l10n.t("shared.actions.cancel"), role: .cancel) { deleteItem = nil }
        } message: { _ in
            Text(l10n.t("native.profiles.deleteMessage"))
        }
        .onChange(of: model.commandRequest) { _ in
            consumeCommandRequest()
        }
        .onAppear {
            consumeCommandRequest()
        }
    }

    private func consumeCommandRequest() {
        guard let request = model.commandRequest else { return }
        switch request.kind {
        case .importProfile:
            showImportSheet = true
            model.commandRequest = nil
        case .showRuntimeConfig:
            showRuntimeSheet = true
            model.commandRequest = nil
        case .showBackup:
            break
        }
    }

    @ViewBuilder
    private var moreMenu: some View {
        Button {
            importLocalFile()
        } label: {
            Label(l10n.t("native.profiles.importLocal"), systemImage: "folder")
        }
        Button {
            showCreateLocalSheet = true
        } label: {
            Label(l10n.t("native.profiles.createLocal"), systemImage: "doc.badge.plus")
        }
        Divider()
        Button {
            editorContext = ProfileEditorContext(title: "\(l10n.t("native.profiles.globalMerge"))", tab: .merge, isGlobal: true, globalKind: .merge)
        } label: {
            Label(l10n.t("native.profiles.globalMerge"), systemImage: "square.stack.3d.down.right")
        }
        .disabled(model.hasConfigLoadFailure || model.isReloadingAfterRestore)
        Button {
            editorContext = ProfileEditorContext(title: "\(l10n.t("native.profiles.globalScript"))", tab: .script, isGlobal: true, globalKind: .script)
        } label: {
            Label(l10n.t("native.profiles.globalScript"), systemImage: "curlybraces")
        }
        .disabled(model.hasConfigLoadFailure || model.isReloadingAfterRestore)
        Divider()
        Button {
            showRuntimeSheet = true
        } label: {
            Label(l10n.t("native.profiles.runtimeTitle"), systemImage: "doc.plaintext")
        }
        Button {
            Task { _ = await model.applyConfiguration() }
        } label: {
            Label(l10n.t("profiles.page.actions.reactivate"), systemImage: "arrow.clockwise")
        }
        .disabled(model.currentProfile == nil || model.isApplyingConfig)
    }

    private func importLocalFile() {
        guard let url = Panels.chooseFile(title: l10n.t("native.profiles.importLocal"), allowedExtensions: ["yaml", "yml"]) else { return }
        Task { _ = await model.importLocalProfile(from: url) }
    }

    private func openEditor(profile: ProfileItem, tab: ProfileEditorTab) {
        editorContext = ProfileEditorContext(title: "\(profile.name) — \(l10n.t("native.profiles.editor.title"))", tab: tab, isGlobal: false, globalKind: nil, profileUID: profile.uid)
    }
}

// MARK: - Profile card

struct ProfileCardView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    let profile: ProfileItem
    let isActive: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onEdit: (ProfileEditorTab) -> Void
    let onQR: () -> Void
    let onDelete: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    @State private var hovering = false

    private var isUpdating: Bool { model.updatingProfileUIDs.contains(profile.uid) }
    private var isActivating: Bool { model.activatingProfileUID == profile.uid && model.isSwitchingProfile }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 11) {
                IconTile(systemName: profile.type == .remote ? "cloud.fill" : "doc.fill", tint: profile.type == .remote ? .vergeAccent : .vergeTeal, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if isActive {
                            Badge(text: l10n.t("native.profiles.active"), tone: .success, icon: "checkmark.circle.fill", compact: true)
                        }
                    }
                    HStack(spacing: 6) {
                        Badge(text: l10n.t(profile.type == .remote ? "profiles.modals.profileForm.types.remote" : "profiles.modals.profileForm.types.local"), tone: profile.type == .remote ? .accent : .teal, compact: true)
                        if let desc = profile.desc, !desc.isEmpty {
                            Text(desc)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.vergeTextSecondary)
                                .lineLimit(1)
                        } else if profile.type == .remote, let host = profile.url.flatMap({ URL(string: $0)?.host }) {
                            Text(host)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Color.vergeTextTertiary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                Menu {
                    cardMenu
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.vergeFillSubtle))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if let extra = profile.extra, extra.total > 0 {
                usageView(extra: extra)
            }

            HStack(spacing: 12) {
                if let updated = profile.updated {
                    Label(Format.relative(Date(timeIntervalSince1970: TimeInterval(updated))), systemImage: "clock")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.vergeTextTertiary)
                }
                if profile.type == .remote {
                    if let next = nextUpdateDate {
                        Label("\(l10n.t("native.profiles.nextUpdate")) \(Format.relative(next))", systemImage: "calendar.badge.clock")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.vergeTextTertiary)
                            .lineLimit(1)
                    } else if !(profile.option?.allowAutoUpdate ?? true) {
                        Label(l10n.t("native.profiles.noSchedule"), systemImage: "calendar.badge.minus")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.vergeTextTertiary)
                    }
                } else if let file = profile.file {
                    Label(file, systemImage: "doc")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.vergeTextTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Divider().opacity(0.55)

            HStack(spacing: 8) {
                if isActive {
                    Label(l10n.t("native.profiles.active"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.vergeSuccess)
                } else {
                    Button {
                        Task { await model.activateProfile(uid: profile.uid) }
                    } label: {
                        if isActivating {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini).scaleEffect(0.65)
                                Text(l10n.t("native.profiles.activate"))
                            }
                        } else {
                            Label(l10n.t("native.profiles.activate"), systemImage: "play.fill")
                        }
                    }
                    .buttonStyle(.verge(prominent: true))
                    .disabled(model.isSwitchingProfile || model.isApplyingConfig)
                }
                if profile.type == .remote {
                    Button {
                        Task { await model.updateProfile(uid: profile.uid) }
                    } label: {
                        if isUpdating {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini).scaleEffect(0.65)
                                Text(l10n.t("native.profiles.updating"))
                            }
                        } else {
                            Label(l10n.t("native.home.updateProfile"), systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(.verge())
                    .disabled(isUpdating)
                }
                Spacer()
                Button {
                    onEdit(.config)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .frame(width: 28, height: 24)
                }
                .buttonStyle(.verge())
                .help(l10n.t("native.profiles.editor.config"))
            }
            .opacity(isActivating ? 0.8 : 1)
        }
        .vergeCard(padding: 15)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isActive ? Color.vergeAccent.opacity(0.55) : Color.clear, lineWidth: 1.5)
        )
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isActive ? Color.vergeAccent.opacity(0.035) : (hovering ? Color.vergeCardHover.opacity(0.25) : Color.clear))
        )
        .onHover { hovering = $0 }
        .contextMenu { cardMenu }
    }

    @ViewBuilder
    private var cardMenu: some View {
        Button {
            Task { await model.activateProfile(uid: profile.uid) }
        } label: {
            Label(l10n.t("native.profiles.activate"), systemImage: "play.fill")
        }
        .disabled(isActive)

        if profile.type == .remote {
            Button {
                Task { await model.updateProfile(uid: profile.uid) }
            } label: {
                Label(l10n.t("native.home.updateProfile"), systemImage: "arrow.triangle.2.circlepath")
            }
            Button {
                Task { await model.updateProfile(uid: profile.uid, viaProxy: true) }
            } label: {
                Label(l10n.t("native.profiles.updateViaProxy"), systemImage: "network")
            }
        }
        Divider()
        Button { onEdit(.info) } label: { Label(l10n.t("native.profiles.editor.info"), systemImage: "info.circle") }
        Button { onEdit(.config) } label: { Label(l10n.t("native.profiles.editor.config"), systemImage: "doc.text") }
        Button { onEdit(.merge) } label: { Label(l10n.t("native.profiles.editor.merge"), systemImage: "square.stack.3d.down.right") }
        Button { onEdit(.script) } label: { Label(l10n.t("native.profiles.editor.script"), systemImage: "curlybraces") }
        Button { onEdit(.rules) } label: { Label(l10n.t("native.profiles.editor.rules"), systemImage: "list.bullet.indent") }
        Button { onEdit(.proxies) } label: { Label(l10n.t("native.profiles.editor.proxies"), systemImage: "point.3.connected.trianglepath.dotted") }
        Button { onEdit(.groups) } label: { Label(l10n.t("native.profiles.editor.groups"), systemImage: "square.stack.3d.up") }
        Divider()
        if let url = profile.url, !url.isEmpty {
            Button {
                onQR()
            } label: {
                Label(l10n.t("native.profiles.qr"), systemImage: "qrcode")
            }
            Button {
                model.copySubscriptionURL(profile)
            } label: {
                Label(l10n.t("native.profiles.copyUrl"), systemImage: "link")
            }
        }
        Button {
            Task { await model.revealProfileFile(uid: profile.uid) }
        } label: {
            Label(l10n.t("native.profiles.openFile"), systemImage: "folder")
        }
        Divider()
        Button { onMoveUp() } label: { Label(l10n.t("native.profiles.moveUp"), systemImage: "arrow.up") }.disabled(!canMoveUp)
        Button { onMoveDown() } label: { Label(l10n.t("native.profiles.moveDown"), systemImage: "arrow.down") }.disabled(!canMoveDown)
        Divider()
        Button(role: .destructive) { onDelete() } label: {
            Label(l10n.t("shared.actions.delete"), systemImage: "trash")
        }
    }

    private var nextUpdateDate: Date? {
        guard profile.type == .remote, profile.option?.allowAutoUpdate ?? true,
              let interval = profile.option?.updateInterval, interval > 0,
              let updated = profile.updated else { return nil }
        let clamped = min(interval, ProfileUpdateLimits.maxIntervalMinutes)
        return Date(timeIntervalSince1970: TimeInterval(updated) + TimeInterval(clamped) * 60)
    }

    private func usageView(extra: ProfileExtra) -> some View {
        let used = extra.upload + extra.download
        let fraction = extra.total > 0 ? min(1, Double(used) / Double(extra.total)) : 0
        let expired = extra.expire > 0 && Date(timeIntervalSince1970: TimeInterval(extra.expire)) < Date()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(l10n.t("native.profiles.usage"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.vergeTextSecondary)
                Spacer()
                Text("\(Format.bytes(used)) / \(Format.bytes(extra.total))")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.vergeFillSubtle)
                    Capsule()
                        .fill(fraction > 0.9 ? Color.vergeDanger : fraction > 0.7 ? Color.vergeWarning : Color.vergeAccent)
                        .frame(width: max(4, proxy.size.width * fraction))
                }
            }
            .frame(height: 6)
            HStack {
                Text(l10n.t("native.profiles.remaining") + " " + Format.bytes(max(0, extra.total - used)))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.vergeTextTertiary)
                Spacer()
                if extra.expire > 0 {
                    let date = Date(timeIntervalSince1970: TimeInterval(extra.expire))
                    Text(expired ? l10n.t("native.profiles.expired") : "\(l10n.t("native.profiles.expires")) \(Format.dateTime(date))")
                        .font(.system(size: 11, weight: expired ? .semibold : .regular))
                        .foregroundStyle(expired ? Color.vergeDanger : Color.vergeTextTertiary)
                } else {
                    Text(l10n.t("native.profiles.neverExpires"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.vergeTextTertiary)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.vergeFillSubtle))
    }
}

// MARK: - Import sheet

struct ImportProfileSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var name = ""
    @State private var userAgent = ""
    @State private var timeout = "20"
    @State private var updateInterval = ""
    @State private var useClashProxy = false
    @State private var allowAutoUpdate = true
    @State private var acceptInvalidCerts = false
    @State private var localError: String?

    var body: some View {
        SheetChrome(title: l10n.t("native.profiles.importUrlTitle"), subtitle: l10n.t("profiles.page.importForm.placeholder"), width: 520) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    field(title: l10n.t("profiles.modals.profileForm.fields.subscriptionUrl")) {
                        TextField("https://example.com/subscription", text: $url)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                    }
                    field(title: l10n.t("shared.labels.name")) {
                        TextField(l10n.t("native.profiles.namePlaceholder"), text: $name)
                            .textFieldStyle(.roundedBorder)
                    }
                    Divider().opacity(0.6)
                    Text(l10n.t("native.profiles.options"))
                        .font(.system(size: 12.5, weight: .semibold))
                    field(title: l10n.t("native.profiles.userAgent")) {
                        TextField("Clash Verge", text: $userAgent)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack(spacing: 12) {
                        field(title: l10n.t("native.profiles.timeout")) {
                            TextField("20", text: $timeout)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 100)
                        }
                        field(title: l10n.t("native.profiles.updateInterval")) {
                            TextField("—", text: $updateInterval)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 130)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(l10n.t("native.profiles.allowAutoUpdate"), isOn: $allowAutoUpdate)
                        Toggle(l10n.t("native.profiles.useClashProxy"), isOn: $useClashProxy)
                        Toggle(l10n.t("native.profiles.acceptInvalidCerts"), isOn: $acceptInvalidCerts)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12.5))
                    if let localError {
                        ErrorBanner(message: localError)
                    }
                    if let error = model.lastErrorMessage, model.importingProfile {
                        ErrorBanner(message: error)
                    }
                }
                .padding(22)
            }
            .frame(maxHeight: 520)

            SheetFooter(
                primaryTitle: model.importingProfile ? l10n.t("native.profiles.importing") : l10n.t("shared.actions.confirm"),
                primaryDisabled: model.importingProfile,
                onCancel: { dismiss() },
                onPrimary: { submit() }
            )
        }
    }

    @ViewBuilder
    private func field<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.vergeTextSecondary)
            content()
        }
    }

    private func submit() {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed), let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme), parsed.host != nil else {
            localError = l10n.t("profiles.page.feedback.errors.invalidUrl")
            return
        }
        var option = ProfileOption()
        if !userAgent.trimmingCharacters(in: .whitespaces).isEmpty { option.userAgent = userAgent.trimmingCharacters(in: .whitespaces) }
        if let value = Int(timeout.trimmingCharacters(in: .whitespaces)), value > 0 { option.timeoutSeconds = value }
        if let value = Int(updateInterval.trimmingCharacters(in: .whitespaces)), value > 0 { option.updateInterval = value }
        option.allowAutoUpdate = allowAutoUpdate
        option.selfProxy = useClashProxy
        option.acceptInvalidCerts = acceptInvalidCerts
        localError = nil
        Task {
            let ok = await model.importRemoteProfile(
                url: trimmed,
                name: name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name.trimmingCharacters(in: .whitespaces),
                option: option,
                useClashProxy: useClashProxy
            )
            if ok { dismiss() } else { localError = model.lastErrorMessage ?? l10n.t("profiles.page.feedback.errors.importFailed") }
        }
    }
}

// MARK: - Create local sheet

struct CreateLocalProfileSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var yaml = ClashDefaults.itemLocalTemplate
    @State private var localError: String?

    var body: some View {
        SheetChrome(title: l10n.t("native.profiles.createTitle"), width: 620) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(l10n.t("native.profiles.localName"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                    TextField(l10n.t("native.profiles.localName"), text: $name)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(l10n.t("native.profiles.localYaml"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                    CodeEditor(text: $yaml, minHeight: 320)
                }
                if let localError { ErrorBanner(message: localError) }
            }
            .padding(22)
            SheetFooter(
                primaryTitle: l10n.t("shared.actions.save"),
                primaryDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty || model.importingProfile,
                onCancel: { dismiss() },
                onPrimary: {
                    Task {
                        let ok = await model.createLocalProfile(name: name.trimmingCharacters(in: .whitespaces), contents: yaml)
                        if ok { dismiss() } else { localError = model.lastErrorMessage }
                    }
                }
            )
        }
    }
}

// MARK: - Editor

enum ProfileEditorTab: String, CaseIterable, Identifiable {
    case info, config, merge, script, rules, proxies, groups
    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .info: return "native.profiles.editor.info"
        case .config: return "native.profiles.editor.config"
        case .merge: return "native.profiles.editor.merge"
        case .script: return "native.profiles.editor.script"
        case .rules: return "native.profiles.editor.rules"
        case .proxies: return "native.profiles.editor.proxies"
        case .groups: return "native.profiles.editor.groups"
        }
    }

    var companionKind: ProfileCompanionKind? {
        switch self {
        case .merge: return .merge
        case .script: return .script
        case .rules: return .rules
        case .proxies: return .proxies
        case .groups: return .groups
        case .info, .config: return nil
        }
    }
}

struct ProfileEditorContext: Identifiable {
    let id = UUID()
    let title: String
    let tab: ProfileEditorTab
    let isGlobal: Bool
    let globalKind: ProfileCompanionKind?
    var profileUID: String? = nil
}

private struct ProfileInfoState: Equatable {
    var name = ""
    var desc = ""
    var url = ""
    var userAgent = ""
    var updateInterval = ""
    var timeoutSeconds = "20"
    var allowAutoUpdate = true
    var useClashProxy = false
    var acceptInvalidCerts = false
}

private enum EditorPendingAction: Identifiable {
    case close
    case reload
    case switchTab(ProfileEditorTab)

    var id: String {
        switch self {
        case .close: return "close"
        case .reload: return "reload"
        case .switchTab(let tab): return "tab-\(tab.rawValue)"
        }
    }
}

struct ProfileEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    let context: ProfileEditorContext

    @State private var selectedTab: ProfileEditorTab
    @State private var text = ""
    @State private var originalText = ""
    @State private var loading = false
    @State private var saving = false
    @State private var saved = false
    @State private var localError: String?
    @State private var infoError: String?
    @State private var pendingAction: EditorPendingAction?
    @State private var infoBaseline: ProfileInfoState?

    // Info fields
    @State private var name = ""
    @State private var desc = ""
    @State private var url = ""
    @State private var userAgent = ""
    @State private var updateInterval = ""
    @State private var timeoutSeconds = "20"
    @State private var allowAutoUpdate = true
    @State private var useClashProxy = false
    @State private var acceptInvalidCerts = false

    init(context: ProfileEditorContext) {
        self.context = context
        self._selectedTab = State(initialValue: context.tab)
    }

    private var availableTabs: [ProfileEditorTab] {
        if context.isGlobal {
            return [context.globalKind == .script ? .script : .merge]
        }
        return [.info, .config, .merge, .script, .rules, .proxies, .groups]
    }

    private var infoState: ProfileInfoState {
        ProfileInfoState(
            name: name, desc: desc, url: url, userAgent: userAgent, updateInterval: updateInterval,
            timeoutSeconds: timeoutSeconds, allowAutoUpdate: allowAutoUpdate,
            useClashProxy: useClashProxy, acceptInvalidCerts: acceptInvalidCerts
        )
    }

    private var isInfoTab: Bool { selectedTab == .info }
    private var isDirty: Bool {
        if loading { return false }
        if isInfoTab { return infoBaseline != infoState }
        return text != originalText
    }

    private var editorSubtitle: String {
        context.isGlobal ? l10n.t("native.profiles.extensions") : l10n.t(selectedTab.titleKey)
    }

    var body: some View {
        SheetChrome(title: context.title, subtitle: editorSubtitle, width: 940, onClose: {
            requestAction(.close)
        }) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if availableTabs.count > 1 {
                        Picker("", selection: Binding(
                            get: { selectedTab },
                            set: { newTab in
                                guard newTab != selectedTab else { return }
                                if isDirty {
                                    pendingAction = .switchTab(newTab)
                                } else {
                                    selectedTab = newTab
                                }
                            }
                        )) {
                            ForEach(availableTabs) { tab in
                                Text(l10n.t(tab.titleKey)).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    } else {
                        Label(l10n.t(selectedTab.titleKey), systemImage: selectedTab == .script ? "curlybraces" : "square.stack.3d.down.right")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    Spacer()
                    if saved {
                        Label(l10n.t("native.profiles.editor.saved"), systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.vergeSuccess)
                            .transition(.opacity)
                    } else if isDirty {
                        Label(l10n.t("native.profiles.editor.unsaved"), systemImage: "circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.vergeWarning)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 11)

                if loading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 440)
                } else if isInfoTab {
                    infoForm
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if let localError { ErrorBanner(message: localError).padding(.horizontal, 22) }
                        CodeEditor(text: $text, minHeight: 430)
                            .padding(.horizontal, 22)
                        if selectedTab == .script && !context.isGlobal {
                            Text(l10n.t("profiles.modals.editor.enhance.order"))
                                .font(.system(size: 11))
                                .foregroundStyle(Color.vergeTextTertiary)
                                .padding(.horizontal, 22)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 8)
                }

                SheetFooter(leading: {
                    if !isInfoTab {
                        Button(l10n.t("native.profiles.editor.reload")) {
                            requestAction(.reload)
                        }
                        .buttonStyle(.verge())
                        .disabled(loading || saving)
                    }
                }, primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"), primaryDisabled: loading || saving || !isDirty, primaryShortcut: "s", onCancel: {
                    requestAction(.close)
                }, onPrimary: {
                    Task { await save() }
                })
            }
        }
        .task(id: selectedTab) {
            await loadCurrentTab()
        }
        .onChange(of: text) { newText in
            if newText != originalText { saved = false }
        }
        .onChange(of: infoState) { newState in
            if let infoBaseline, newState != infoBaseline { saved = false }
        }
        .alert(
            l10n.t("native.profiles.editor.discard"),
            isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }),
            presenting: pendingAction
        ) { action in
            Button(l10n.t("native.profiles.editor.discard"), role: .destructive) {
                pendingAction = nil
                perform(action)
            }
            Button(l10n.t("shared.actions.cancel"), role: .cancel) { pendingAction = nil }
        } message: { _ in
            Text(l10n.t("native.profiles.editor.discardHint"))
        }
    }

    private var infoForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let infoError { ErrorBanner(message: infoError) }
                if let localError { ErrorBanner(message: localError) }
                formField(l10n.t("shared.labels.name")) {
                    TextField(l10n.t("shared.labels.name"), text: $name)
                        .textFieldStyle(.roundedBorder)
                }
                formField(l10n.t("profiles.modals.profileForm.fields.description")) {
                    TextField(l10n.t("profiles.modals.profileForm.fields.description"), text: $desc)
                        .textFieldStyle(.roundedBorder)
                }
                if let current = model.profiles.item(uid: context.profileUID ?? ""), current.type == .remote {
                    formField(l10n.t("profiles.modals.profileForm.fields.subscriptionUrl")) {
                        TextField("https://example.com/subscription", text: $url)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    Divider().opacity(0.6)
                    HStack(alignment: .top, spacing: 14) {
                        formField(l10n.t("native.profiles.userAgent")) {
                            TextField("Clash Verge", text: $userAgent)
                                .textFieldStyle(.roundedBorder)
                        }
                        formField(l10n.t("native.profiles.timeout")) {
                            TextField("20", text: $timeoutSeconds)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 110)
                        }
                        formField(l10n.t("native.profiles.updateInterval")) {
                            TextField("1440", text: $updateInterval)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 130)
                        }
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        Toggle(l10n.t("native.profiles.allowAutoUpdate"), isOn: $allowAutoUpdate)
                        Toggle(l10n.t("native.profiles.useClashProxy"), isOn: $useClashProxy)
                        Toggle(l10n.t("native.profiles.acceptInvalidCerts"), isOn: $acceptInvalidCerts)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12.5))
                    if !updateInterval.isEmpty, let value = Int(updateInterval), value > 0, value < 1440 {
                        Text(l10n.t("profiles.modals.profileForm.warnings.frequentUpdate", ["minutes": "1440"]))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.vergeWarning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(22)
        }
        .frame(maxHeight: 480)
    }

    private func formField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.vergeTextSecondary)
            content()
        }
    }

    private func requestAction(_ action: EditorPendingAction) {
        if isDirty {
            pendingAction = action
        } else {
            perform(action)
        }
    }

    private func perform(_ action: EditorPendingAction) {
        switch action {
        case .close:
            dismiss()
        case .reload:
            Task { await loadCurrentTab() }
        case .switchTab(let tab):
            selectedTab = tab
        }
    }

    private func loadCurrentTab() async {
        let tab = selectedTab
        let context = self.context
        loading = true
        localError = nil
        infoError = nil
        saved = false
        defer {
            if selectedTab == tab { loading = false }
        }
        guard let profileUID = context.profileUID else {
            let kind = context.globalKind ?? .merge
            let uid = await model.globalCompanionUID(kind)
            guard let content = await model.readRawFile(uid: uid) else {
                if !Task.isCancelled, selectedTab == tab { localError = l10n.t("profiles.page.feedback.errors.readFailed") }
                return
            }
            guard !Task.isCancelled, selectedTab == tab else { return }
            text = content
            originalText = content
            return
        }
        switch tab {
        case .info:
            guard let item = model.profiles.item(uid: profileUID) else {
                localError = l10n.t("profiles.page.feedback.errors.readFailed")
                return
            }
            name = item.name
            desc = item.desc ?? ""
            url = item.url ?? ""
            userAgent = item.option?.userAgent ?? ""
            updateInterval = item.option?.updateInterval.map(String.init) ?? ""
            timeoutSeconds = item.option?.timeoutSeconds.map(String.init) ?? "20"
            allowAutoUpdate = item.option?.allowAutoUpdate ?? true
            useClashProxy = item.option?.selfProxy ?? false
            acceptInvalidCerts = item.option?.acceptInvalidCerts ?? false
            infoBaseline = infoState
        case .config:
            guard let content = await model.readProfileFile(uid: profileUID) else {
                if !Task.isCancelled, selectedTab == tab { localError = l10n.t("profiles.page.feedback.errors.readFailed") }
                return
            }
            guard !Task.isCancelled, selectedTab == tab else { return }
            text = content
            originalText = content
        case .merge, .script, .rules, .proxies, .groups:
            let kind = selectedTab.companionKind ?? .merge
            guard let uid = await model.companionUID(profileUID: profileUID, kind: kind),
                  let content = await model.readRawFile(uid: uid) else {
                if !Task.isCancelled, selectedTab == tab { localError = l10n.t("profiles.page.feedback.errors.readFailed") }
                return
            }
            guard !Task.isCancelled, selectedTab == tab else { return }
            text = content
            originalText = content
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        localError = nil
        infoError = nil
        defer { saving = false }
        if selectedTab == .info {
            guard let profileUID = context.profileUID else { return }
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                infoError = l10n.t("native.profiles.editor.nameRequired")
                return
            }
            let item = model.profiles.item(uid: profileUID)
            if item?.type == .remote {
                let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let parsed = URL(string: trimmedURL), let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme), parsed.host != nil else {
                    infoError = l10n.t("profiles.page.feedback.errors.invalidUrl")
                    return
                }
                let timeoutText = timeoutSeconds.trimmingCharacters(in: .whitespaces)
                let timeoutValue = timeoutText.isEmpty ? 20 : Int(timeoutText)
                guard let timeoutValue, (1...60000).contains(timeoutValue) else {
                    infoError = l10n.t("native.profiles.editor.invalidTimeout")
                    return
                }
                let intervalText = updateInterval.trimmingCharacters(in: .whitespaces)
                let intervalValue = intervalText.isEmpty ? 0 : Int(intervalText)
                guard let intervalValue, (0...ProfileUpdateLimits.maxIntervalMinutes).contains(intervalValue) else {
                    infoError = l10n.t("native.profiles.editor.invalidInterval")
                    return
                }
                var option = ProfileOption()
                option.userAgent = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
                option.timeoutSeconds = timeoutValue
                option.updateInterval = intervalValue
                option.allowAutoUpdate = allowAutoUpdate
                option.selfProxy = useClashProxy
                option.acceptInvalidCerts = acceptInvalidCerts
                let ok = await model.patchProfile(
                    uid: profileUID,
                    name: trimmedName,
                    desc: desc,
                    url: trimmedURL,
                    option: option
                )
                if ok {
                    infoBaseline = infoState
                    withAnimation { saved = true }
                } else {
                    infoError = model.lastErrorMessage ?? l10n.t("native.profiles.saveFailed")
                }
            } else {
                let ok = await model.patchProfile(uid: profileUID, name: trimmedName, desc: desc, url: nil, option: nil)
                if ok {
                    infoBaseline = infoState
                    withAnimation { saved = true }
                } else {
                    infoError = model.lastErrorMessage ?? l10n.t("native.profiles.saveFailed")
                }
            }
            return
        }

        let ok: Bool
        if let profileUID = context.profileUID {
            if selectedTab == .config {
                ok = await model.saveProfileFile(uid: profileUID, contents: text)
            } else {
                let kind = selectedTab.companionKind ?? .merge
                guard let uid = await model.companionUID(profileUID: profileUID, kind: kind) else {
                    localError = l10n.t("native.profiles.saveFailed")
                    return
                }
                ok = await model.saveRawFile(uid: uid, contents: text)
            }
        } else {
            let kind = context.globalKind ?? .merge
            let uid = await model.globalCompanionUID(kind)
            ok = await model.saveRawFile(uid: uid, contents: text)
        }
        if ok {
            originalText = text
            withAnimation { saved = true }
        } else {
            localError = model.lastErrorMessage ?? l10n.t("native.profiles.saveFailed")
        }
    }
}

// MARK: - Runtime config sheet

struct RuntimeConfigSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        SheetChrome(title: l10n.t("native.profiles.runtimeTitle"), subtitle: model.paths.runtimeConfigFile.path, width: 880) {
            VStack(spacing: 0) {
                ScrollView {
                    CodeEditor(text: .constant(text), isEditable: false, minHeight: 480)
                        .padding(22)
                }
                SheetFooter(leading: {
                    Button(l10n.t("native.profiles.editor.reload")) { text = model.readRuntimeConfigText() }
                        .buttonStyle(.verge())
                    Button(l10n.t("native.common.copy")) {
                        model.copyToClipboard(text, toast: l10n.t("native.common.copied"))
                    }
                    .buttonStyle(.verge())
                }, primaryTitle: l10n.t("native.common.done"), showCancel: false, onCancel: { dismiss() }, onPrimary: { dismiss() })
            }
        }
        .onAppear { text = model.readRuntimeConfigText() }
    }
}

// MARK: - QR sheet

struct QRCodeSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss
    let item: ProfileItem
    @State private var cachedImage: Image?

    var body: some View {
        SheetChrome(title: l10n.t("native.profiles.qrTitle"), subtitle: item.name, width: 380) {
            VStack(spacing: 14) {
                if let url = item.url, !url.isEmpty {
                    (cachedImage ?? Image(systemName: "qrcode"))
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 248, height: 248)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
                    Text(url)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                } else {
                    EmptyStateView(icon: "qrcode", title: l10n.t("native.profiles.qrTitle"), description: l10n.t("native.profiles.noUrlForQR"))
                        .frame(height: 260)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            SheetFooter(primaryTitle: l10n.t("native.common.copy"), primaryDisabled: item.url?.isEmpty ?? true, cancelTitle: l10n.t("native.common.close"), onCancel: { dismiss() }, onPrimary: {
                model.copySubscriptionURL(item)
            })
        }
        .task(id: item.url) {
            if let url = item.url, !url.isEmpty {
                cachedImage = qrImage(for: url)
            }
        }
    }

    private func qrImage(for text: String) -> Image {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)) else {
            return Image(systemName: "qrcode")
        }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return Image(nsImage: image)
    }
}
