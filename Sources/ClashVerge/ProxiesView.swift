import Foundation
import SwiftUI
import ClashVergeCore

// MARK: - Helpers

private enum ProxySortOption: String, CaseIterable, Identifiable {
    case `default`
    case delay
    case name

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .default: return "native.proxies.sortDefault"
        case .delay: return "native.proxies.sortDelay"
        case .name: return "native.proxies.sortName"
        }
    }

    var systemImage: String {
        switch self {
        case .default: return "list.bullet"
        case .delay: return "speedometer"
        case .name: return "textformat"
        }
    }
}

private struct ProxyMemberItem: Identifiable {
    let order: Int
    let name: String
    let node: ProxyNode
    let delay: DelayState?
    var id: String { name }
}

private enum ProxyTypeFormat {
    static func readable(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Unknown" }
        switch trimmed.lowercased() {
        case "urltest", "url-test":
            return "URLTest"
        case "loadbalance", "load-balance":
            return "LoadBalance"
        case "rejectdrop", "reject-drop":
            return "RejectDrop"
        default:
            return trimmed.prefix(1).uppercased() + String(trimmed.dropFirst())
        }
    }

    static func strategyIcon(_ raw: String) -> String {
        switch raw.lowercased() {
        case "selector", "select": return "slider.horizontal.3"
        case "urltest", "url-test": return "speedometer"
        case "fallback": return "arrow.triangle.2.circlepath"
        case "loadbalance", "load-balance": return "arrow.left.arrow.right"
        case "relay": return "point.3.connected.trianglepath.dotted"
        default: return "square.stack"
        }
    }

    static func strategyDescriptionKey(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "selector", "select": return "proxies.components.enums.strategies.select"
        case "urltest", "url-test": return "proxies.components.enums.strategies.url-test"
        case "fallback": return "proxies.components.enums.strategies.fallback"
        case "loadbalance", "load-balance": return "proxies.components.enums.strategies.load-balance"
        case "relay": return "proxies.components.enums.strategies.relay"
        default: return nil
        }
    }

    static func isSelectableGroup(_ raw: String) -> Bool {
        // mihomo only accepts PUT /proxies/:group for selector groups.
        let lower = raw.lowercased()
        return lower == "selector" || lower == "select"
    }

    static func tone(_ raw: String) -> BadgeTone {
        switch raw.lowercased() {
        case "selector", "select", "urltest", "url-test", "fallback", "loadbalance", "load-balance", "relay", "smart":
            return .accent
        case "direct":
            return .teal
        case "reject", "rejectdrop", "reject-drop":
            return .danger
        default:
            return .neutral
        }
    }
}

private func proxyByteText(_ value: Int) -> String {
    value <= 0 ? "0 B" : Format.bytes(value)
}

private func parseISO8601Date(_ raw: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: raw) { return date }
    return ISO8601DateFormatter().date(from: raw)
}

// MARK: - Proxies view

struct ProxiesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    @State private var selectedGroupName: String?
    @State private var sortOption: ProxySortOption = .default
    @State private var searchText = ""
    @State private var showProviders = false

    var body: some View {
        VStack(spacing: 14) {
            header
            if !model.isCoreRunning || model.proxySnapshot.groups.isEmpty {
                emptyContent
            } else {
                HStack(spacing: 14) {
                    groupNavigator
                    groupDetail
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.vergeCanvas)
        .onAppear { syncSelection() }
        .onChange(of: model.proxySnapshot.groups.map(\.name)) { _ in
            syncSelection()
        }
        .sheet(isPresented: $showProviders) {
            ProxyProvidersSheet()
                .environmentObject(model)
                .environmentObject(l10n)
        }
    }

    // MARK: Header

    private var header: some View {
        PageHeader(l10n.t("layout.components.navigation.tabs.proxies")) {
            if model.isApplyingConfig {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.85)
                    .help(l10n.t("native.common.working"))
            }

            modeSelector

            Button {
                Task { await model.refreshProxies() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.verge())
            .help(l10n.t("native.proxies.refresh"))
            .disabled(!model.isCoreRunning)

            Button {
                Task { await model.testAllProxies() }
            } label: {
                HStack(spacing: 5) {
                    if model.testingAllProxies {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                            .frame(width: 11, height: 11)
                    } else {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(model.testingAllProxies ? l10n.t("native.proxies.testing") : l10n.t("native.proxies.testAll"))
                }
            }
            .buttonStyle(.verge())
            .disabled(!model.isCoreRunning || model.testingAllProxies || model.proxySnapshot.groups.isEmpty)

            Button {
                showProviders = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 11, weight: .semibold))
                    Text(l10n.t("native.proxies.providers.title"))
                }
            }
            .buttonStyle(.verge())
        }
    }

    private var modeSelector: some View {
        HStack(spacing: 2) {
            ForEach(ClashMode.allCases) { mode in
                let selected = model.proxyMode == mode
                Button {
                    Task { await model.switchMode(mode) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(l10n.t(mode.titleKey))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(selected ? Color.white : Color.vergeTextSecondary)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(selected ? Color.vergeAccent : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!model.isCoreRunning)
                .help(l10n.t(mode.descriptionKey))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(Color.vergeFillSubtle))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(Color.vergeBorder, lineWidth: 1)
        )
        .opacity(model.isCoreRunning ? 1 : 0.5)
    }

    // MARK: Empty state

    private var emptyContent: some View {
        EmptyStateView(
            icon: "point.3.connected.trianglepath.dotted",
            title: l10n.t("native.proxies.empty.title"),
            description: l10n.t("native.proxies.empty.description")
        ) {
            emptyActions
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
    private var emptyActions: some View {
        HStack(spacing: 10) {
            if model.isCoreBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                    Text(coreBusyLabel)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
            } else {
                Button {
                    Task { await model.restartCore() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text(l10n.t("proxies.page.empty.actions.restartCore"))
                    }
                }
                .buttonStyle(.verge(prominent: model.currentProfile != nil))
                .disabled(model.currentProfile == nil)
            }

            Button {
                model.currentPage = .profiles
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                    Text(l10n.t("proxies.page.empty.actions.openProfiles"))
                }
            }
            .buttonStyle(.verge(prominent: model.currentProfile == nil))
        }
    }

    private var coreBusyLabel: String {
        switch model.coreState {
        case .starting: return l10n.t("native.core.starting")
        case .stopping: return l10n.t("native.core.stopping")
        default: return l10n.t("native.common.working")
        }
    }

    // MARK: Group navigator

    private var groupNavigator: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(l10n.t("native.proxies.groups"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.86))
                Spacer()
                Text("\(model.proxySnapshot.groups.count)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.vergeTextTertiary)
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)

            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(model.proxySnapshot.groups) { group in
                        GroupNavigatorRow(
                            group: group,
                            isSelected: selectedGroup?.name == group.name,
                            delay: group.now.flatMap { delayState(forName: $0) }
                        ) {
                            selectedGroupName = group.name
                        }
                    }
                }
                .padding(.bottom, 2)
            }
        }
        .padding(10)
        .frame(width: 215)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.vergeCard))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.vergeBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 2)
    }

    // MARK: Group detail

    private var selectedGroup: ProxyNode? {
        if let name = selectedGroupName, let match = model.proxySnapshot.groups.first(where: { $0.name == name }) {
            return match
        }
        return model.proxySnapshot.groups.first
    }

    @ViewBuilder
    private var groupDetail: some View {
        if let group = selectedGroup {
            groupDetailContent(group)
        } else {
            EmptyStateView(
                icon: "point.3.connected.trianglepath.dotted",
                title: l10n.t("native.proxies.empty.title"),
                description: l10n.t("native.proxies.empty.description")
            )
        }
    }

    private func groupDetailContent(_ group: ProxyNode) -> some View {
        let items = members(for: group)
        return VStack(spacing: 12) {
            groupHeader(group, filteredCount: items.count)
            groupGrid(group, items: items)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func groupHeader(_ group: ProxyNode, filteredCount: Int) -> some View {
        let isTesting = model.testingGroups.contains(group.name)
        let now = group.now ?? ""
        let total = group.all?.count ?? 0
        let selectable = ProxyTypeFormat.isSelectableGroup(group.type) && model.isCoreRunning
        let queryActive = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let description = strategyDescription(group.type)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(group.name)
                            .font(.system(size: 20, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Badge(text: ProxyTypeFormat.readable(group.type), tone: .accent, icon: ProxyTypeFormat.strategyIcon(group.type))
                            .help(description)
                    }
                    HStack(spacing: 8) {
                        if !now.isEmpty {
                            HStack(spacing: 4) {
                                Text(l10n.t("native.proxies.current"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color.vergeTextSecondary)
                                Text(now)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.primary.opacity(0.86))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Text(l10n.t("native.proxies.nodeCount", ["count": "\(total)"]))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.vergeTextSecondary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 8)

                Button {
                    Task { await model.testGroupDelays(groupName: group.name) }
                } label: {
                    HStack(spacing: 5) {
                        if isTesting {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.65)
                                .frame(width: 11, height: 11)
                        } else {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        Text(isTesting ? l10n.t("native.proxies.testing") : l10n.t("native.proxies.testGroup"))
                    }
                }
                .buttonStyle(.verge())
                .disabled(!model.isCoreRunning || isTesting)

                sortMenu
            }

            HStack(spacing: 8) {
                SearchField(text: $searchText, placeholder: l10n.t("native.proxies.search"), width: 260)
                if queryActive {
                    Text("\(filteredCount) / \(total)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.vergeTextSecondary)
                }
                Spacer(minLength: 0)
                if !selectable {
                    Text(description)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.vergeTextTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(description)
                }
            }
        }
        .vergeCard(padding: 14)
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ProxySortOption.allCases) { option in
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
                Text(l10n.t("native.proxies.sort"))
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
        .help(l10n.t("native.proxies.sort"))
    }

    private func groupGrid(_ group: ProxyNode, items: [ProxyMemberItem]) -> some View {
        let selectable = ProxyTypeFormat.isSelectableGroup(group.type) && model.isCoreRunning
        return Group {
            if items.isEmpty {
                emptyMembersView
            } else {
                ScrollView {
                    LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            ProxyNodeCard(group: group, member: item, isSelectable: selectable) {
                                select(member: item, in: group)
                            }
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var gridColumns: [GridItem] {
        let configured = model.verge.proxyLayoutColumn
        if configured > 0 {
            let count = min(max(configured, 1), 6)
            return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
        }
        return [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 10)]
    }

    private var emptyMembersView: some View {
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 9) {
            ZStack {
                Circle().fill(Color.vergeFillSubtle).frame(width: 46, height: 46)
                Image(systemName: searching ? "magnifyingglass" : "square.stack")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color.vergeTextSecondary)
            }
            Text(searching ? l10n.t("native.proxies.noMatches") : l10n.t("proxies.page.empty.noProxies"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.85))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Data helpers

    private func syncSelection() {
        let names = model.proxySnapshot.groups.map(\.name)
        guard !names.isEmpty else {
            selectedGroupName = nil
            return
        }
        if let current = selectedGroupName, names.contains(current) { return }
        selectedGroupName = names.first
    }

    private func delayState(forName name: String, fallback: ProxyNode? = nil) -> DelayState? {
        if let state = model.proxyDelays[name], state != .idle { return state }
        let node = fallback ?? model.proxySnapshot.proxies[name]
        return node?.latestDelay.map { DelayState.success($0) }
    }

    private func members(for group: ProxyNode) -> [ProxyMemberItem] {
        let raw = group.all ?? []
        var seen = Set<String>()
        var result: [ProxyMemberItem] = []
        var order = 0
        for name in raw where seen.insert(name).inserted {
            let node = model.proxySnapshot.proxies[name] ?? ProxyNode(name: name, type: "Unknown")
            result.append(
                ProxyMemberItem(
                    order: order,
                    name: name,
                    node: node,
                    delay: delayState(forName: name, fallback: node)
                )
            )
            order += 1
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query) || $0.node.type.localizedCaseInsensitiveContains(query)
            }
        }

        switch sortOption {
        case .default:
            break
        case .name:
            result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .delay:
            result.sort { lhs, rhs in
                let left = lhs.delay?.milliseconds ?? Int.max
                let right = rhs.delay?.milliseconds ?? Int.max
                if left != right { return left < right }
                return lhs.order < rhs.order
            }
        }
        return result
    }

    private func select(member: ProxyMemberItem, in group: ProxyNode) {
        guard ProxyTypeFormat.isSelectableGroup(group.type), model.isCoreRunning, member.name != group.now else { return }
        Task { _ = await model.selectProxy(group: group.name, nodeName: member.name) }
    }

    private func strategyDescription(_ raw: String) -> String {
        if let key = ProxyTypeFormat.strategyDescriptionKey(raw) {
            return l10n.t(key)
        }
        return ProxyTypeFormat.readable(raw)
    }
}

// MARK: - Group navigator row

private struct GroupNavigatorRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    let group: ProxyNode
    let isSelected: Bool
    let delay: DelayState?
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 7) {
                    NodeIconView(name: group.name, icon: group.icon, size: 24, showRemote: model.verge.enableGroupIcon)
                    Text(group.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(Color.primary.opacity(0.92))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }

                HStack(spacing: 5) {
                    Text(ProxyTypeFormat.readable(group.type))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .lineLimit(1)
                    Text("·")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.vergeTextTertiary)
                    Text(l10n.t("native.proxies.nodeCount", ["count": "\(group.all?.count ?? 0)"]))
                        .font(.system(size: 10))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let delay {
                        DelayBadgeView(state: delay, compact: true)
                    }
                }

                if let now = group.now, !now.isEmpty {
                    Text(now)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isSelected ? Color.vergeAccent.opacity(0.92) : Color.vergeTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.vergeAccent.opacity(0.12) : (hovered ? Color.vergeFillSubtle : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? Color.vergeAccent.opacity(0.35) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - Proxy card

private struct ProxyNodeCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    let group: ProxyNode
    let member: ProxyMemberItem
    let isSelectable: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    private var isSelected: Bool { group.now == member.name }

    private var isBuiltinPolicy: Bool {
        let upper = member.name.uppercased()
        if ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"].contains(upper) { return true }
        let type = member.node.type.lowercased()
        return ["direct", "reject", "rejectdrop", "reject-drop", "pass", "compatible"].contains(type)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            NodeIconView(name: member.name, icon: member.node.icon, size: 30, showRemote: model.verge.enableGroupIcon)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(member.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.94))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.vergeAccent)
                            .help(l10n.t("native.proxies.current"))
                    }
                }

                HStack(spacing: 5) {
                    Badge(
                        text: ProxyTypeFormat.readable(member.node.type),
                        tone: ProxyTypeFormat.tone(member.node.type),
                        compact: true
                    )
                    DelayBadgeView(state: member.delay, compact: true)
                    Spacer(minLength: 0)
                    if !isBuiltinPolicy {
                        testButton
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.vergeAccent.opacity(0.07) : (hovered ? Color.vergeCardHover : Color.vergeCard))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.vergeAccent.opacity(0.75) : (hovered ? Color.vergeBorderStrong : Color.vergeBorder),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .shadow(color: Color.black.opacity(isSelected ? 0.05 : 0.025), radius: 4, x: 0, y: 1)
        .scaleEffect(hovered && isSelectable ? 1.012 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            if isSelectable { onSelect() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { if isSelectable { onSelect() } }
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.14), value: hovered)
        .animation(.easeOut(duration: 0.16), value: isSelected)
        .contextMenu {
            if !isBuiltinPolicy {
                Button {
                    Task { await model.testDelay(name: member.name) }
                } label: {
                    Label(l10n.t("native.proxies.testNode"), systemImage: "bolt.fill")
                }
            }
            Button {
                model.copyToClipboard(member.name, toast: l10n.t("native.common.copied"))
            } label: {
                Label("\(l10n.t("native.common.copy")) \(l10n.t("shared.labels.name"))", systemImage: "doc.on.doc")
            }
        }
    }

    private var testButton: some View {
        Button {
            Task { await model.testDelay(name: member.name) }
        } label: {
            Group {
                if member.delay?.isTesting == true {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.55)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                }
            }
            .foregroundStyle(Color.vergeTextSecondary)
            .frame(width: 22, height: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.vergeFillSubtle))
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(l10n.t("native.proxies.testNode"))
        .disabled(member.delay?.isTesting == true)
    }
}

// MARK: - Node icon

private struct NodeIconView: View {
    let name: String
    let icon: String?
    let size: CGFloat
    let showRemote: Bool

    var body: some View {
        Group {
            if showRemote, let icon, icon.hasPrefix("http"), let url = URL(string: icon) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .empty, .failure:
                        fallbackTile
                    case .success(let image):
                        image.resizable().scaledToFill()
                    @unknown default:
                        fallbackTile
                    }
                }
            } else {
                fallbackTile
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }

    private var fallbackTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(tint.opacity(0.16))
            Text(initial)
                .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
    }

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    private var tint: Color {
        let palette: [Color] = [
            .vergeAccent,
            .vergeTeal,
            .vergeSuccess,
            .vergeWarning,
            Color(red: 0.87, green: 0.45, blue: 0.22),
        ]
        let sum = name.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) }
        return palette[abs(sum) % palette.count]
    }
}

// MARK: - Providers sheet

private struct ProxyProvidersSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss

    @State private var updatingAll = false

    private var providers: [ProxyProvider] { model.proxySnapshot.providers }

    private var totalProxyCount: Int {
        providers.reduce(0) { $0 + ($1.proxies?.count ?? 0) }
    }

    var body: some View {
        SheetChrome(title: l10n.t("native.proxies.providers.title"), width: 560) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(l10n.t("native.proxies.nodeCount", ["count": "\(totalProxyCount)"]))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .monospacedDigit()
                    Spacer()
                    Button {
                        guard !updatingAll else { return }
                        updatingAll = true
                        Task {
                            await model.updateAllProviders()
                            updatingAll = false
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if updatingAll {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.65)
                                    .frame(width: 11, height: 11)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(l10n.t("native.proxies.providers.updateAll"))
                        }
                    }
                    .buttonStyle(.verge())
                    .disabled(!model.isCoreRunning || providers.isEmpty || updatingAll || !model.updatingProviders.isEmpty)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)

                Divider().opacity(0.6)

                if providers.isEmpty {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle().fill(Color.vergeFillSubtle).frame(width: 46, height: 46)
                            Image(systemName: "shippingbox")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(Color.vergeTextSecondary)
                        }
                        Text(l10n.t("native.proxies.providers.empty"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.vergeTextSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 46)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(providers.indices, id: \.self) { index in
                                ProviderRow(provider: providers[index], showDivider: index < providers.count - 1)
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 4)
                    }
                    .frame(maxHeight: 440)
                }

                Divider().opacity(0.7)

                HStack {
                    Spacer()
                    Button(l10n.t("native.common.close")) {
                        dismiss()
                    }
                    .buttonStyle(.verge(prominent: true))
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ProviderRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    let provider: ProxyProvider
    let showDivider: Bool

    private var isBusy: Bool {
        model.updatingProviders.contains(provider.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                IconTile(systemName: "shippingbox", tint: .vergeAccent, size: 30)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(provider.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(provider.name)
                        if let vehicle = provider.vehicleType, !vehicle.isEmpty {
                            Badge(text: ProxyTypeFormat.readable(vehicle), tone: .neutral, compact: true)
                        }
                        if isBusy {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.65)
                        }
                        Spacer(minLength: 6)
                        Button {
                            Task { await model.updateProvider(name: provider.name) }
                        } label: {
                            Text(l10n.t("native.proxies.providers.update"))
                        }
                        .buttonStyle(.verge())
                        .disabled(isBusy || !model.isCoreRunning)

                        Button {
                            Task { await model.healthCheckProvider(name: provider.name) }
                        } label: {
                            Text(l10n.t("native.proxies.providers.healthCheck"))
                        }
                        .buttonStyle(.verge())
                        .disabled(isBusy || !model.isCoreRunning)
                    }

                    HStack(spacing: 6) {
                        Text(l10n.t("native.proxies.nodeCount", ["count": "\(provider.proxies?.count ?? 0)"]))
                        if let updatedText = updatedAtText {
                            Text("·")
                            Text(updatedText)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .monospacedDigit()

                    if let info = provider.subscriptionInfo, hasSubscriptionInfo(info) {
                        subscriptionUsage(info)
                    }
                }
            }
            .padding(.vertical, 11)

            if showDivider {
                Divider().opacity(0.55)
            }
        }
    }

    private var updatedAtText: String? {
        guard let raw = provider.updatedAt, !raw.isEmpty else { return nil }
        let label = l10n.t("native.profiles.updatedAt")
        if let date = parseISO8601Date(raw) {
            return "\(label) \(Format.relative(date))"
        }
        return "\(label) \(raw)"
    }

    private func hasSubscriptionInfo(_ info: ProxySubscriptionInfo) -> Bool {
        (info.upload ?? 0) > 0 || (info.download ?? 0) > 0 || (info.total ?? 0) > 0 || (info.expire ?? 0) > 0
    }

    private func subscriptionUsage(_ info: ProxySubscriptionInfo) -> some View {
        let upload = max(0, info.upload ?? 0)
        let download = max(0, info.download ?? 0)
        let sum = upload.addingReportingOverflow(download)
        let used = sum.overflow ? Int.max : sum.partialValue
        let total = max(0, info.total ?? 0)
        let fraction = total > 0 ? min(1, Double(used) / Double(total)) : 0
        let expireDate: Date? = {
            guard let expire = info.expire, expire > 0 else { return nil }
            let seconds = expire > 10_000_000_000 ? Double(expire) / 1000 : Double(expire)
            return Date(timeIntervalSince1970: seconds)
        }()
        let expired = expireDate.map { $0 < Date() } ?? false

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(l10n.t("native.proxies.providers.usage"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.vergeTextSecondary)
                Spacer()
                Text(total > 0 ? "\(proxyByteText(used)) / \(proxyByteText(total))" : proxyByteText(used))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.primary.opacity(0.85))
            }

            if total > 0 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.vergeFillSubtle)
                        Capsule()
                            .fill(fraction >= 0.9 ? Color.vergeDanger : Color.vergeAccent)
                            .frame(width: max(fraction > 0 ? 3 : 0, proxy.size.width * CGFloat(fraction)))
                    }
                }
                .frame(height: 5)
            }

            HStack(spacing: 8) {
                Text("↑ \(proxyByteText(upload))")
                Text("↓ \(proxyByteText(download))")
                Spacer(minLength: 0)
                if let expireDate {
                    Text("\(l10n.t("native.profiles.expires")) \(Format.dateTime(expireDate))")
                        .foregroundStyle(expired ? Color.vergeDanger : Color.vergeTextSecondary)
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(Color.vergeTextSecondary)
            .monospacedDigit()
        }
        .padding(.top, 2)
    }
}
