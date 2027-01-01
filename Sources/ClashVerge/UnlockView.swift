import SwiftUI
import ClashVergeCore

struct UnlockView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    @State private var editorItem: UnlockTestItem?
    @State private var showEditor = false
    @State private var editorNonce = UUID()
    @State private var pendingDelete: UnlockTestItem?

    private let columns = [
        GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 12, alignment: .top)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(l10n.t("tests.unlock.page.title"), subtitle: summaryText) {
                headerActions
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    builtInSection
                    customSection
                }
                .padding(.bottom, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.vergeCanvas)
        .sheet(isPresented: $showEditor) {
            CustomTestEditorSheet(item: editorItem)
                .environmentObject(model)
                .environmentObject(l10n)
                .id(editorNonce)
        }
        .alert(l10n.t("native.tests.deleteCustom"), isPresented: deletePresented, presenting: pendingDelete) { item in
            Button(l10n.t("shared.actions.cancel"), role: .cancel) {
                pendingDelete = nil
            }
            Button(l10n.t("shared.actions.delete"), role: .destructive) {
                pendingDelete = nil
                Task { await model.deleteCustomTest(uid: item.uid) }
            }
        } message: { item in
            Text(l10n.t("native.tests.deleteCustomConfirm", ["name": item.name]))
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var headerActions: some View {
        Button {
            Task { await model.testAllUnlock() }
        } label: {
            HStack(spacing: 6) {
                if isTestingAll {
                    ProgressView().controlSize(.mini).scaleEffect(0.66).tint(.white)
                } else {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(isTestingAll ? l10n.t("tests.unlock.page.actions.testing") : l10n.t("tests.page.actions.testAll"))
            }
        }
        .buttonStyle(.verge(prominent: true))
        .disabled(isTestingAll || totalTestCount == 0)

        Button {
            openEditor(nil)
        } label: {
            Label(l10n.t("native.tests.addCustom"), systemImage: "plus")
        }
        .buttonStyle(.verge())
    }

    // MARK: - Sections

    private var builtInSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(
                l10n.t("native.tests.builtIn"),
                trailing: "\(MediaUnlockService.builtInProviders.count)"
            )
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(MediaUnlockService.builtInProviders) { provider in
                    BuiltInUnlockCard(provider: provider)
                }
            }
        }
    }

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(l10n.t("native.tests.custom"), trailing: "\(model.verge.testList.count)")
            if model.verge.testList.isEmpty {
                emptyCustomCard
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(model.verge.testList, id: \.uid) { item in
                        CustomUnlockCard(
                            item: item,
                            onEdit: { openEditor(item) },
                            onDelete: { pendingDelete = item }
                        )
                    }
                }
            }
        }
    }

    private var emptyCustomCard: some View {
        VStack(spacing: 10) {
            IconTile(systemName: "globe", tint: .vergeTextSecondary, size: 32)
            VStack(spacing: 3) {
                Text(l10n.t("native.tests.noCustomTests"))
                    .font(.system(size: 13, weight: .semibold))
                Text(l10n.t("native.tests.noCustomTestsHint"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                openEditor(nil)
            } label: {
                Label(l10n.t("native.tests.addCustom"), systemImage: "plus")
            }
            .buttonStyle(.verge(prominent: true))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, 18)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.vergeCard.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.vergeBorderStrong, style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
        )
    }

    // MARK: - Derived data

    private var totalTestCount: Int {
        MediaUnlockService.builtInProviders.count + model.verge.testList.count
    }

    private var passedTestCount: Int {
        var ids = MediaUnlockService.builtInProviders.map(\.id)
        ids.append(contentsOf: model.verge.testList.map(\.uid))
        return ids.reduce(0) { partial, id in
            switch model.unlockResults[id]?.status {
            case .yes, .completed, .originalsOnly: return partial + 1
            default: return partial
            }
        }
    }

    private var summaryText: String {
        l10n.t("native.tests.summary", ["yes": "\(passedTestCount)", "total": "\(totalTestCount)"])
    }

    private var isTestingAll: Bool {
        !model.unlockRunning.isEmpty
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { newValue in if !newValue { pendingDelete = nil } }
        )
    }

    private func openEditor(_ item: UnlockTestItem?) {
        editorItem = item
        editorNonce = UUID()
        showEditor = true
    }
}

// MARK: - Cards

private struct BuiltInUnlockCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    let provider: UnlockProvider

    private var result: UnlockResult? { model.unlockResults[provider.id] }
    private var isRunning: Bool { model.unlockRunning.contains(provider.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                IconTile(systemName: provider.systemImage, tint: UnlockStyle.providerTint(provider.id), size: 32)
                Text(provider.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            statusArea
            Spacer(minLength: 0)
            Divider().opacity(0.5)
            HStack(spacing: 8) {
                UnlockTestButton(providerID: provider.id, isRunning: isRunning)
                Spacer(minLength: 4)
                if let result {
                    Text(Format.relative(result.testedAt))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.vergeTextTertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 156, maxHeight: 156, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.vergeCard))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(UnlockStyle.borderColor(for: result?.status), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 2)
    }

    private var statusArea: some View {
        HStack(alignment: .top, spacing: 6) {
            UnlockStatusBadge(status: result?.status)
            if let result, !result.detail.isEmpty {
                Text(result.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
    }
}

private struct CustomUnlockCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    let item: UnlockTestItem
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var result: UnlockResult? { model.unlockResults[item.uid] }
    private var isRunning: Bool { model.unlockRunning.contains(item.uid) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                IconTile(systemName: "globe", tint: .vergeTeal, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(item.url)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.vergeTextTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.url)
                }
                Spacer(minLength: 4)
            }
            .frame(height: 32)
            statusArea
            Spacer(minLength: 0)
            Divider().opacity(0.5)
            HStack(spacing: 6) {
                UnlockTestButton(providerID: item.uid, isRunning: isRunning)
                Spacer(minLength: 4)
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeFillSubtle))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(l10n.t("native.tests.editCustom"))
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.vergeDanger)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeDanger.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeDanger.opacity(0.2), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(l10n.t("native.tests.deleteCustom"))
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 156, maxHeight: 156, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.vergeCard))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(UnlockStyle.borderColor(for: result?.status), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 2)
    }

    private var statusArea: some View {
        HStack(alignment: .top, spacing: 6) {
            UnlockStatusBadge(status: result?.status)
            if let result, !result.detail.isEmpty {
                Text(result.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
    }
}

private struct UnlockStatusBadge: View {
    @EnvironmentObject private var l10n: Localization
    let status: UnlockStatus?

    var body: some View {
        Badge(
            text: UnlockStyle.statusText(status, l10n: l10n),
            tone: UnlockStyle.statusTone(status),
            compact: true
        )
    }
}

private struct UnlockTestButton: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    let providerID: String
    let isRunning: Bool

    var body: some View {
        Button {
            Task { await model.testUnlock(providerID: providerID) }
        } label: {
            HStack(spacing: 5) {
                if isRunning {
                    ProgressView().controlSize(.mini).scaleEffect(0.64)
                    Text(l10n.t("tests.unlock.page.actions.testing"))
                } else {
                    Text(l10n.t("tests.components.item.actions.test"))
                }
            }
        }
        .buttonStyle(.verge())
        .disabled(isRunning)
    }
}

// MARK: - Style helpers

@MainActor
private enum UnlockStyle {
    static func statusText(_ status: UnlockStatus?, l10n: Localization) -> String {
        guard let status else { return l10n.t("native.tests.noResults") }
        return l10n.t("tests.statuses.test.\(status.rawValue)")
    }

    static func statusTone(_ status: UnlockStatus?) -> BadgeTone {
        guard let status else { return .neutral }
        switch status {
        case .yes, .completed, .originalsOnly:
            return .success
        case .no, .disallowedIsp, .noDisney, .unsupportedRegion:
            return .danger
        case .risky:
            return .warning
        case .failed, .failedNetwork:
            return .warning
        case .pending:
            return .neutral
        }
    }

    static func borderColor(for status: UnlockStatus?) -> Color {
        switch statusTone(status) {
        case .success:
            return Color.vergeSuccess.opacity(0.42)
        case .danger:
            return Color.vergeDanger.opacity(0.36)
        case .warning:
            return Color.vergeWarning.opacity(0.36)
        default:
            return Color.vergeBorder
        }
    }

    static func providerTint(_ id: String) -> Color {
        switch id {
        case "netflix", "youtube":
            return .vergeDanger
        case "chatgpt":
            return .vergeTeal
        case "claude":
            return .vergeWarning
        case "spotify":
            return .vergeSuccess
        case "tiktok", "muse":
            return .vergePurple
        case "bahamut", "prime_video":
            return .vergeTeal
        default:
            return .vergeAccent
        }
    }
}

// MARK: - Custom test editor

private struct CustomTestEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss

    let existing: UnlockTestItem
    @State private var name: String
    @State private var urlString: String
    @State private var localError: String?
    @State private var saving = false

    init(item: UnlockTestItem?) {
        self.existing = item ?? UnlockTestItem(uid: "", name: "", icon: nil, url: "")
        _name = State(initialValue: item?.name ?? "")
        _urlString = State(initialValue: item?.url ?? "")
    }

    private var isEditing: Bool {
        !existing.uid.isEmpty
    }

    var body: some View {
        SheetChrome(
            title: l10n.t(isEditing ? "tests.modals.test.title.edit" : "tests.modals.test.title.create"),
            width: 460
        ) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    field(label: l10n.t("native.tests.name")) {
                        TextField(l10n.t("native.tests.namePlaceholder"), text: $name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeInset))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
                    }
                    field(label: l10n.t("native.tests.url")) {
                        TextField(l10n.t("native.tests.urlPlaceholder"), text: $urlString)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, design: .monospaced))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeInset))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
                    }
                    if let localError {
                        ErrorBanner(message: localError)
                    }
                }
                .padding(22)

                SheetFooter(
                    primaryTitle: saving ? l10n.t("native.common.working") : l10n.t("shared.actions.save"),
                    primaryDisabled: saving,
                    onCancel: { dismiss() },
                    onPrimary: { save() }
                )
            }
        }
    }

    @ViewBuilder
    private func field<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.vergeTextSecondary)
            content()
        }
    }

    private func save() {
        guard !saving else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            localError = l10n.t("tests.modals.test.errors.nameRequired")
            return
        }
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            localError = l10n.t("tests.modals.test.errors.urlRequired")
            return
        }
        guard let parsed = URL(string: trimmedURL),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host,
              !host.isEmpty else {
            localError = l10n.t("profiles.page.feedback.errors.invalidUrl")
            return
        }
        localError = nil
        let item = UnlockTestItem(
            uid: existing.uid.isEmpty ? UUID().uuidString : existing.uid,
            name: trimmedName,
            icon: existing.icon,
            url: trimmedURL
        )
        saving = true
        Task {
            await model.saveCustomTest(item)
            saving = false
            if model.verge.testList.contains(where: { $0.uid == item.uid }) {
                dismiss()
            }
        }
    }
}
