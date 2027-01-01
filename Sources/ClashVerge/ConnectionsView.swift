import Foundation
import SwiftUI
import ClashVergeCore

// MARK: - Helpers

private enum ConnectionSortOption: String, CaseIterable, Identifiable {
    case `default`
    case host
    case download
    case upload
    case started

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .default: return "native.connections.sortDefault"
        case .host: return "native.connections.sortHost"
        case .download: return "native.connections.sortDownload"
        case .upload: return "native.connections.sortUpload"
        case .started: return "native.connections.sortTime"
        }
    }

    var systemImage: String {
        switch self {
        case .default: return "list.bullet"
        case .host: return "globe"
        case .download: return "arrow.down"
        case .upload: return "arrow.up"
        case .started: return "clock"
        }
    }
}

private struct ConnectionColumns {
    let showsRule: Bool
    let showsChains: Bool
    let showsProcess: Bool
    let showsDuration: Bool
    let ruleWidth: CGFloat
    let chainsWidth: CGFloat
    let downloadWidth: CGFloat
    let uploadWidth: CGFloat
    let durationWidth: CGFloat
    let processWidth: CGFloat

    init(rowWidth: CGFloat) {
        if rowWidth >= 700 {
            showsRule = true
            showsChains = true
            showsProcess = true
            showsDuration = true
            ruleWidth = 110
            chainsWidth = 120
            downloadWidth = 68
            uploadWidth = 68
            durationWidth = 58
            processWidth = 100
        } else if rowWidth >= 540 {
            showsRule = true
            showsChains = true
            showsProcess = false
            showsDuration = true
            ruleWidth = 100
            chainsWidth = 110
            downloadWidth = 68
            uploadWidth = 68
            durationWidth = 58
            processWidth = 0
        } else if rowWidth >= 360 {
            showsRule = false
            showsChains = false
            showsProcess = false
            showsDuration = true
            ruleWidth = 0
            chainsWidth = 0
            downloadWidth = 64
            uploadWidth = 64
            durationWidth = 56
            processWidth = 0
        } else {
            showsRule = false
            showsChains = false
            showsProcess = false
            showsDuration = false
            ruleWidth = 0
            chainsWidth = 0
            downloadWidth = 56
            uploadWidth = 56
            durationWidth = 0
            processWidth = 0
        }
    }
}

private func connectionByteText(_ value: Int) -> String {
    value <= 0 ? "0 B" : Format.bytes(value)
}

// MARK: - Connections view

struct ConnectionsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    @State private var searchText = ""
    @State private var sortOption: ConnectionSortOption = .default
    @State private var selectedID: String?
    @State private var showCloseAllConfirm = false

    var body: some View {
        VStack(spacing: 14) {
            header
            if !model.isCoreRunning || model.connections.connections.isEmpty {
                emptyContent
            } else {
                content(items: filteredConnections)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.vergeCanvas)
        .onChange(of: model.connections.connections.map(\.id)) { newIDs in
            if let current = selectedID, !newIDs.contains(current) {
                selectedID = nil
            }
        }
        .confirmationDialog(
            l10n.t("native.connections.closeAllTitle"),
            isPresented: $showCloseAllConfirm,
            titleVisibility: .visible
        ) {
            Button(l10n.t("shared.actions.closeAll"), role: .destructive) {
                Task { await model.closeAllConnections() }
            }
            Button(l10n.t("shared.actions.cancel"), role: .cancel) {}
        } message: {
            Text(l10n.t("native.connections.closeAllConfirm", ["count": "\(model.connections.connections.count)"]))
        }
    }

    // MARK: Header

    private var header: some View {
        PageHeader(
            l10n.t("layout.components.navigation.tabs.connections"),
            subtitle: subtitleText
        ) {
            SearchField(text: $searchText, placeholder: l10n.t("native.connections.searchShort"), width: 180)

            if model.connectionsPaused {
                Badge(text: l10n.t("native.connections.paused"), tone: .warning, icon: "pause.fill")
            }

            Button {
                model.connectionsPaused.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.connectionsPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(model.connectionsPaused ? l10n.t("shared.actions.resume") : l10n.t("shared.actions.pause"))
                }
            }
            .buttonStyle(.verge(prominent: model.connectionsPaused, tint: .vergeWarning))
            .disabled(!model.isCoreRunning)

            Button {
                showCloseAllConfirm = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text(l10n.t("shared.actions.closeAll"))
                }
                .foregroundStyle(Color.vergeDanger)
            }
            .buttonStyle(.verge())
            .disabled(model.connections.connections.isEmpty || !model.isCoreRunning)

            Button {
                Task { await model.refreshConnectionSnapshot() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.verge())
            .help(l10n.t("native.common.refresh"))
            .disabled(!model.isCoreRunning || model.connectionsPaused)

            sortMenu
        }
    }

    private var subtitleText: String {
        let count = model.connections.connections.count
        let state = model.connectionsPaused ? l10n.t("native.connections.paused") : l10n.t("native.connections.live")
        return "\(l10n.t("native.home.activeConnections")): \(count) · \(state)"
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ConnectionSortOption.allCases) { option in
                Button {
                    sortOption = option
                } label: {
                    if sortOption == option {
                        Label(l10n.t(option.titleKey), systemImage: "checkmark")
                    } else {
                        Label(l10n.t(option.titleKey), systemImage: option.systemImage)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(l10n.t("native.connections.sort"))
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeFillSubtle))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.vergeBorder, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(l10n.t("native.connections.sort"))
    }

    // MARK: Empty state

    private var emptyContent: some View {
        EmptyStateView(
            icon: "network",
            title: l10n.t("native.connections.empty.title"),
            description: l10n.t("native.connections.empty.description")
        ) {
            emptyAction
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.vergeCard))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.vergeBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 2)
    }

    @ViewBuilder
    private var emptyAction: some View {
        if !model.isCoreRunning {
            if model.isCoreBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                    Text(coreBusyLabel)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
            } else if model.currentProfile == nil {
                Button {
                    model.currentPage = .profiles
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text(l10n.t("proxies.page.empty.actions.openProfiles"))
                    }
                }
                .buttonStyle(.verge(prominent: true))
            } else {
                Button {
                    Task { _ = await model.startCore(showErrors: true) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(l10n.t("native.core.start"))
                    }
                }
                .buttonStyle(.verge(prominent: true))
            }
        }
    }

    private var coreBusyLabel: String {
        switch model.coreState {
        case .starting: return l10n.t("native.core.starting")
        case .stopping: return l10n.t("native.core.stopping")
        default: return l10n.t("native.common.working")
        }
    }

    // MARK: Content

    private func content(items: [ConnectionItem]) -> some View {
        VStack(spacing: 12) {
            summaryStrip
            GeometryReader { geo in
                HStack(alignment: .top, spacing: 12) {
                    listCard(items: items)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let connection = selectedConnection {
                        ConnectionInspector(connection: connection) {
                            selectedID = nil
                        }
                        .frame(width: 280)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .animation(.easeOut(duration: 0.16), value: selectedID)
            }
        }
    }

    private var summaryStrip: some View {
        HStack(spacing: 10) {
            StatTile(
                title: l10n.t("native.home.activeConnections"),
                value: "\(model.connections.connections.count)",
                icon: "network",
                tint: .vergeAccent
            )
            StatTile(
                title: l10n.t("connections.components.fields.dlSpeed"),
                value: Format.speed(model.traffic.download),
                icon: "arrow.down.circle.fill",
                tint: .vergeTeal,
                footnote: "\(l10n.t("shared.labels.downloaded")) \(connectionByteText(model.connections.downloadTotal))"
            )
            StatTile(
                title: l10n.t("connections.components.fields.ulSpeed"),
                value: Format.speed(model.traffic.upload),
                icon: "arrow.up.circle.fill",
                tint: .vergeAccent,
                footnote: "\(l10n.t("shared.labels.uploaded")) \(connectionByteText(model.connections.uploadTotal))"
            )
        }
    }

    private func listCard(items: [ConnectionItem]) -> some View {
        GeometryReader { geo in
            let columns = ConnectionColumns(rowWidth: max(0, geo.size.width - 28))
            VStack(spacing: 0) {
                headerRow(columns)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                Divider().opacity(0.7)

                if items.isEmpty {
                    noResultsView
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items.indices, id: \.self) { index in
                                let item = items[index]
                                ConnectionRowView(
                                    connection: item,
                                    columns: columns,
                                    isSelected: selectedID == item.id
                                ) {
                                    if selectedID == item.id {
                                        selectedID = nil
                                    } else {
                                        selectedID = item.id
                                    }
                                }
                                if index < items.count - 1 {
                                    Divider().opacity(0.45).padding(.horizontal, 10)
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.vergeCard))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.vergeBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 2)
        }
    }

    private func headerRow(_ columns: ConnectionColumns) -> some View {
        HStack(spacing: 10) {
            Text(l10n.t("connections.components.fields.host"))
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if columns.showsRule {
                Text(l10n.t("connections.components.fields.rule"))
                    .frame(width: columns.ruleWidth, alignment: .leading)
            }
            if columns.showsChains {
                Text(l10n.t("connections.components.fields.chains"))
                    .frame(width: columns.chainsWidth, alignment: .leading)
            }
            Text(l10n.t("native.connections.sortDownload"))
                .frame(width: columns.downloadWidth, alignment: .trailing)
            Text(l10n.t("native.connections.sortUpload"))
                .frame(width: columns.uploadWidth, alignment: .trailing)
            if columns.showsDuration {
                Text(l10n.t("native.connections.duration"))
                    .frame(width: columns.durationWidth, alignment: .trailing)
            }
            if columns.showsProcess {
                Text(l10n.t("connections.components.fields.process"))
                    .frame(width: columns.processWidth, alignment: .leading)
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.vergeTextSecondary)
        .lineLimit(1)
    }

    private var noResultsView: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(Color.vergeFillSubtle).frame(width: 40, height: 40)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.vergeTextSecondary)
            }
            Text(l10n.t("native.connections.noMatches"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.vergeTextSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Data helpers

    private var selectedConnection: ConnectionItem? {
        guard let selectedID else { return nil }
        return model.connections.connections.first { $0.id == selectedID }
    }

    private var filteredConnections: [ConnectionItem] {
        let base = model.connections.connections
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [ConnectionItem]
        if query.isEmpty {
            filtered = base
        } else {
            filtered = base.filter { matchesSearch($0, query: query) }
        }
        return sortedConnections(filtered)
    }

    private func matchesSearch(_ connection: ConnectionItem, query: String) -> Bool {
        let m = connection.metadata
        let candidates: [String] = [
            m.displayHost,
            m.host ?? "",
            m.destinationIP ?? "",
            m.sourceIP ?? "",
            connection.rule,
            connection.rulePayload,
            connection.chains.joined(separator: " "),
            m.process ?? "",
            m.processPath ?? "",
            m.inboundName ?? "",
            m.network ?? "",
            m.type ?? "",
        ]
        return candidates.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func sortedConnections(_ list: [ConnectionItem]) -> [ConnectionItem] {
        switch sortOption {
        case .default:
            return list
        case .host:
            return list.enumerated().sorted { lhs, rhs in
                let comparison = lhs.element.metadata.displayHost.localizedCaseInsensitiveCompare(rhs.element.metadata.displayHost)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return lhs.offset < rhs.offset
            }.map { $0.element }
        case .download:
            return list.enumerated().sorted { lhs, rhs in
                if lhs.element.download != rhs.element.download { return lhs.element.download > rhs.element.download }
                return lhs.offset < rhs.offset
            }.map { $0.element }
        case .upload:
            return list.enumerated().sorted { lhs, rhs in
                if lhs.element.upload != rhs.element.upload { return lhs.element.upload > rhs.element.upload }
                return lhs.offset < rhs.offset
            }.map { $0.element }
        case .started:
            return list.enumerated().sorted { lhs, rhs in
                let left = lhs.element.startDate ?? .distantPast
                let right = rhs.element.startDate ?? .distantPast
                if left != right { return left > right }
                return lhs.offset < rhs.offset
            }.map { $0.element }
        }
    }
}

// MARK: - Row

private struct ConnectionRowView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    let connection: ConnectionItem
    let columns: ConnectionColumns
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            hostCell
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if columns.showsRule {
                ruleCell
                    .frame(width: columns.ruleWidth, alignment: .leading)
            }
            if columns.showsChains {
                chainsCell
                    .frame(width: columns.chainsWidth, alignment: .leading)
            }

            Text(connectionByteText(connection.download))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.primary.opacity(0.85))
                .lineLimit(1)
                .frame(width: columns.downloadWidth, alignment: .trailing)

            Text(connectionByteText(connection.upload))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.primary.opacity(0.85))
                .lineLimit(1)
                .frame(width: columns.uploadWidth, alignment: .trailing)

            if columns.showsDuration {
                Text(durationText)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.vergeTextSecondary)
                    .lineLimit(1)
                    .frame(width: columns.durationWidth, alignment: .trailing)
            }

            if columns.showsProcess {
                Text(processText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: columns.processWidth, alignment: .leading)
                    .help(processHelp)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 42)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.vergeAccent.opacity(0.11) : (hovered ? Color.vergeFillSubtle : Color.clear))
        )
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.vergeAccent)
                    .frame(width: 2.5, height: 22)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onTapGesture { onSelect() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { onSelect() }
        .onHover { hovered = $0 }
        .contextMenu {
            Button(role: .destructive) {
                Task { await model.closeConnection(id: connection.id) }
            } label: {
                Label(l10n.t("connections.components.actions.closeConnection"), systemImage: "xmark.circle")
            }
            Divider()
            if let host = copyHost {
                Button {
                    model.copyToClipboard(host, toast: l10n.t("native.common.copied"))
                } label: {
                    Label("\(l10n.t("native.common.copy")) \(l10n.t("connections.components.fields.host"))", systemImage: "doc.on.doc")
                }
            }
            if let destination = copyDestination {
                Button {
                    model.copyToClipboard(destination, toast: l10n.t("native.common.copied"))
                } label: {
                    Label("\(l10n.t("native.common.copy")) \(l10n.t("native.connections.destination"))", systemImage: "doc.on.doc")
                }
            }
        }
    }

    private var hostCell: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(hostText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.middle)
            if let subtitle = hostSubtitle {
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.vergeTextTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var ruleCell: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(connection.rule.isEmpty ? "—" : connection.rule)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
            if !connection.rulePayload.isEmpty {
                Text(connection.rulePayload)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var chainsCell: some View {
        Text(chainsText)
            .font(.system(size: 11.5))
            .foregroundStyle(Color.vergeTextSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(chainsText)
    }

    private var hostText: String {
        let host = connection.metadata.displayHost
        return host.isEmpty ? "—" : host
    }

    private var hostSubtitle: String? {
        let m = connection.metadata
        if let host = m.host, !host.isEmpty, let ip = m.destinationIP, !ip.isEmpty, ip != host {
            let port = (m.destinationPort ?? "").trimmingCharacters(in: .whitespaces)
            return port.isEmpty ? ip : "\(ip):\(port)"
        }
        if let sniff = m.sniffHost, !sniff.isEmpty, sniff != m.displayHost {
            return sniff
        }
        let combo = [m.type ?? "", m.network ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return combo.isEmpty ? nil : combo
    }

    private var chainsText: String {
        connection.chains.isEmpty ? "—" : connection.chains.joined(separator: " → ")
    }

    private var processText: String {
        let m = connection.metadata
        if let process = m.process, !process.isEmpty { return process }
        if let path = m.processPath, !path.isEmpty { return (path as NSString).lastPathComponent }
        return "—"
    }

    private var processHelp: String {
        let m = connection.metadata
        let parts = [m.process ?? "", m.processPath ?? ""].filter { !$0.isEmpty }
        return parts.joined(separator: "\n")
    }

    private var durationText: String {
        guard let start = connection.startDate else { return "—" }
        return Format.duration(Date().timeIntervalSince(start))
    }

    private var copyHost: String? {
        let host = connection.metadata.displayHost
        return host.isEmpty ? nil : host
    }

    private var copyDestination: String? {
        let m = connection.metadata
        var host = m.destinationIP ?? ""
        if host.isEmpty { host = m.host ?? "" }
        guard !host.isEmpty else { return nil }
        if let port = m.destinationPort, !port.isEmpty {
            if host.contains(":") && !host.hasPrefix("[") {
                return "[\(host)]:\(port)"
            }
            return "\(host):\(port)"
        }
        return host
    }
}

// MARK: - Inspector

private struct ConnectionInspector: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    let connection: ConnectionItem
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(hostText)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(l10n.t("native.connections.detail"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
                Spacer(minLength: 4)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.vergeFillSubtle))
                }
                .buttonStyle(.plain)
                .help(l10n.t("native.common.close"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    networkSection
                    routingSection
                    processSection
                    trafficSection
                }
                .padding(14)
            }

            Divider().opacity(0.6)

            Button {
                Task { await model.closeConnection(id: connection.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(l10n.t("connections.components.actions.closeConnection"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.verge(prominent: true, tint: .vergeDanger))
            .padding(14)
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.vergeCard))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.vergeBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 2)
    }

    private var networkSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(l10n.t("native.connections.network"))
            VStack(spacing: 0) {
                InfoRow(label: l10n.t("native.connections.type"), value: connection.metadata.type ?? "")
                InfoRow(label: l10n.t("native.connections.network"), value: connection.metadata.network ?? "")
                InfoRow(label: l10n.t("connections.components.fields.destination"), value: destinationText)
                InfoRow(label: l10n.t("connections.ruleDialog.destinationIp"), value: connection.metadata.destinationIP ?? "")
                InfoRow(label: l10n.t("native.connections.source"), value: sourceText)
                if let sniff = connection.metadata.sniffHost, !sniff.isEmpty {
                    InfoRow(label: l10n.t("native.connections.sniffHost"), value: sniff)
                }
            }
        }
    }

    private var routingSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(l10n.t("native.connections.routing"))
            VStack(spacing: 0) {
                InfoRow(label: l10n.t("connections.components.fields.rule"), value: connection.rule)
                if !connection.rulePayload.isEmpty {
                    InfoRow(label: l10n.t("native.rules.payload"), value: connection.rulePayload)
                }
                InfoRow(label: l10n.t("connections.components.fields.chains"), value: chainsText)
                if let special = connection.metadata.specialProxy, !special.isEmpty {
                    InfoRow(label: l10n.t("native.connections.specialProxy"), value: special)
                }
                if let inbound = connection.metadata.inboundName, !inbound.isEmpty {
                    InfoRow(label: l10n.t("native.connections.inbound"), value: inbound)
                }
            }
        }
    }

    private var processSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(l10n.t("native.connections.process"))
            VStack(alignment: .leading, spacing: 0) {
                InfoRow(label: l10n.t("shared.labels.name"), value: connection.metadata.process ?? "")
                if let path = connection.metadata.processPath, !path.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l10n.t("native.connections.path"))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.vergeTextSecondary)
                        Text(path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(7)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.vergeFillSubtle))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.vergeBorder, lineWidth: 1)
                            )
                    }
                    .padding(.vertical, 4)
                }
                if let uid = connection.metadata.uid {
                    InfoRow(label: l10n.t("native.connections.uid"), value: String(uid))
                }
            }
        }
    }

    private var trafficSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(l10n.t("native.profiles.usage"))
            VStack(spacing: 0) {
                InfoRow(label: l10n.t("shared.labels.downloaded"), value: connectionByteText(connection.download))
                InfoRow(label: l10n.t("shared.labels.uploaded"), value: connectionByteText(connection.upload))
                InfoRow(label: l10n.t("native.connections.started"), value: Format.dateTime(connection.startDate))
                InfoRow(label: l10n.t("native.connections.duration"), value: durationText)
            }
        }
    }

    private var hostText: String {
        let host = connection.metadata.displayHost
        return host.isEmpty ? "—" : host
    }

    private var destinationText: String {
        let m = connection.metadata
        let host = m.displayHost
        guard !host.isEmpty else { return "" }
        guard let port = m.destinationPort, !port.isEmpty else { return host }
        if host.contains(":") && !host.hasPrefix("[") { return "[\(host)]:\(port)" }
        return "\(host):\(port)"
    }

    private var sourceText: String {
        let m = connection.metadata
        let ip = m.sourceIP ?? ""
        guard !ip.isEmpty else { return "" }
        guard let port = m.sourcePort, !port.isEmpty else { return ip }
        if ip.contains(":") && !ip.hasPrefix("[") { return "[\(ip)]:\(port)" }
        return "\(ip):\(port)"
    }

    private var chainsText: String {
        connection.chains.joined(separator: " → ")
    }

    private var durationText: String {
        guard let start = connection.startDate else { return "—" }
        return Format.duration(Date().timeIntervalSince(start))
    }
}
