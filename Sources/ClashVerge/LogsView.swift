import SwiftUI
import ClashVergeCore

struct LogsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    @State private var source: LogSource = .app
    @State private var level: LogLevelFilter = .all
    @State private var newestFirst = true
    @State private var searchText = ""
    @State private var showClearConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(l10n.t("layout.components.navigation.tabs.logs")) {
                headerActions
            }
            logCard
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.vergeCanvas)
        .alert(l10n.t("native.logs.clearConfirm"), isPresented: $showClearConfirm) {
            Button(l10n.t("shared.actions.cancel"), role: .cancel) {}
            Button(l10n.t("shared.actions.clear"), role: .destructive) {
                model.clearLogs(source: source)
                model.showToast(l10n.t("native.logs.cleared"), style: .success, duration: 1.6)
            }
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var headerActions: some View {
        Picker(l10n.t("native.logs.source"), selection: $source) {
            Text(l10n.t("native.logs.sourceApp")).tag(LogSource.app)
            Text(l10n.t("native.logs.sourceCore")).tag(LogSource.core)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 180)
        .help(l10n.t("native.logs.source"))

        Menu {
            ForEach(LogLevelFilter.allCases) { option in
                Button {
                    level = option
                } label: {
                    if level == option {
                        Label(l10n.t(option.titleKey), systemImage: "checkmark")
                    } else {
                        Text(l10n.t(option.titleKey))
                    }
                }
            }
        } label: {
            LogsFilterChip(
                title: l10n.t("native.logs.level"),
                value: l10n.t(level.titleKey),
                maxTextWidth: 50
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(l10n.t("native.logs.level"))

        Button {
            newestFirst.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(l10n.t(newestFirst ? "logs.actions.showAscending" : "logs.actions.showDescending"))
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .buttonStyle(.verge())
        .help(l10n.t(newestFirst ? "logs.actions.showAscending" : "logs.actions.showDescending"))

        Button {
            showClearConfirm = true
        } label: {
            Label(l10n.t("shared.actions.clear"), systemImage: "trash")
        }
        .buttonStyle(.verge())
        .disabled(records.isEmpty)

        Button {
            model.openDirectory(model.paths.logsDirectory)
        } label: {
            LogsIconButtonLabel(systemName: "folder")
        }
        .buttonStyle(.plain)
        .help(l10n.t("native.logs.openLogs"))
        .accessibilityLabel(l10n.t("native.logs.openLogs"))

        SearchField(text: $searchText, placeholder: l10n.t("native.logs.search"), width: 150)
    }

    // MARK: - Card

    private var logCard: some View {
        VStack(spacing: 0) {
            statusStrip
            Divider().opacity(0.6)
            if filtered.isEmpty {
                EmptyStateView(
                    icon: "text.alignleft",
                    title: l10n.t("native.logs.empty"),
                    description: l10n.t("native.logs.emptyDescription")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                logList
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .vergeCard(padding: 0)
    }

    private var statusStrip: some View {
        HStack(spacing: 8) {
            Text(l10n.t(source == .app ? "native.logs.sourceApp" : "native.logs.sourceCore"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.86))
            Text("\(filtered.count) / \(records.count)")
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.vergeTextSecondary)
            if level != .all {
                Badge(text: l10n.t(level.titleKey), tone: .accent, compact: true)
            }
            if !trimmedSearch.isEmpty {
                Badge(text: "“\(trimmedSearch)”", tone: .teal, compact: true)
            }
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(isPaused ? Color.vergeWarning : Color.vergeSuccess)
                    .frame(width: 6, height: 6)
                Text(l10n.t(isPaused ? "native.connections.paused" : "native.connections.live"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.vergeTextSecondary)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Color.vergeFillSubtle.opacity(0.55))
    }

    private var logList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(displayed) { record in
                        LogRow(record: record, showCategory: source == .app)
                            .id(record.id)
                        Divider()
                            .opacity(0.28)
                            .padding(.leading, 14)
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: filtered.count) { newCount in
                guard !newestFirst, newCount > 0 else { return }
                scrollToNewest(proxy)
            }
            .onChange(of: displayed.last?.id) { _ in
                guard !newestFirst else { return }
                scrollToNewest(proxy)
            }
        }
        .id("\(source.rawValue)-\(newestFirst ? "desc" : "asc")")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scrollToNewest(_ proxy: ScrollViewProxy) {
        guard let last = displayed.last else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    // MARK: - Derived data

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var records: [LogRecord] {
        source == .app ? model.appLogs : model.coreLogs
    }

    private var filtered: [LogRecord] {
        let query = trimmedSearch.lowercased()
        return records.filter { record in
            guard level.matches(record.level) else { return false }
            guard !query.isEmpty else { return true }
            if record.message.lowercased().contains(query) { return true }
            if record.category.lowercased().contains(query) { return true }
            return record.level.lowercased().contains(query)
        }
    }

    private var displayed: [LogRecord] {
        newestFirst ? Array(filtered.reversed()) : filtered
    }

    private var isPaused: Bool {
        source == .core && !model.isCoreRunning
    }
}

// MARK: - Filter

private enum LogLevelFilter: String, CaseIterable, Identifiable {
    case all
    case debug
    case info
    case warn
    case error

    var id: String { rawValue }
    var titleKey: String { "shared.filters.logLevels.\(rawValue)" }

    func matches(_ rawLevel: String) -> Bool {
        let value = rawLevel.lowercased()
        switch self {
        case .all:
            return true
        case .debug:
            return value == "trace" || value == "debug"
        case .info:
            return value == "info"
        case .warn:
            return value == "warning" || value == "warn"
        case .error:
            return value == "error" || value == "fatal"
        }
    }
}

// MARK: - Row

private struct LogRow: View {
    let record: LogRecord
    let showCategory: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(Format.logDateTime(record.date))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.vergeTextTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 92, alignment: .leading)
                .padding(.top, 1)
            Badge(text: LogRow.levelLabel(record.level), tone: LogRow.levelTone(record.level), compact: true)
                .frame(width: 56, alignment: .leading)
            if showCategory, !record.category.isEmpty {
                Badge(text: record.category, tone: .neutral, compact: true)
                    .frame(width: 76, alignment: .leading)
            }
            Text(record.message)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color.primary.opacity(0.9))
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func levelLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "warning", "warn": return "WARN"
        case "trace": return "TRACE"
        case "fatal": return "FATAL"
        default: return raw.uppercased()
        }
    }

    private static func levelTone(_ raw: String) -> BadgeTone {
        switch raw.lowercased() {
        case "trace", "debug": return .purple
        case "info": return .accent
        case "warning", "warn": return .warning
        case "error", "fatal": return .danger
        default: return .neutral
        }
    }
}

// MARK: - Chrome pieces

private struct LogsFilterChip: View {
    let title: String
    let value: String
    var maxTextWidth: CGFloat = 50

    var body: some View {
        HStack(spacing: 5) {
            Text(title + ":")
                .font(.system(size: 12))
                .foregroundStyle(Color.vergeTextSecondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.9))
                .lineLimit(1)
                .frame(maxWidth: maxTextWidth, alignment: .leading)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Color.vergeTextTertiary)
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeFillSubtle))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
        .help(title)
    }
}

private struct LogsIconButtonLabel: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.primary.opacity(0.85))
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeFillSubtle))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
    }
}
