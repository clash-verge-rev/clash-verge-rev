import SwiftUI
import ClashVergeCore

struct RulesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    @State private var searchText = ""
    @State private var typeFilter: String?
    @State private var policyFilter: String?
    @State private var showProviders = false
    @State private var isRefreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(l10n.t("layout.components.navigation.tabs.rules"), subtitle: subtitleText) {
                headerActions
            }
            if !model.isCoreRunning || model.rules.isEmpty {
                emptyState
            } else {
                rulesCard
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.vergeCanvas)
        .sheet(isPresented: $showProviders) {
            RuleProvidersSheet()
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .task {
            guard model.isCoreRunning else { return }
            if model.rules.isEmpty { await model.refreshRules(silent: true) }
            if model.ruleProviders.isEmpty { await model.refreshRuleProviders() }
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var headerActions: some View {
        SearchField(text: $searchText, placeholder: l10n.t("native.rules.search"), width: 150)

        Menu {
            Button {
                typeFilter = nil
            } label: {
                if typeFilter == nil {
                    Label(l10n.t("native.rules.all"), systemImage: "checkmark")
                } else {
                    Text(l10n.t("native.rules.all"))
                }
            }
            if !typeOptions.isEmpty { Divider() }
            ForEach(typeOptions) { option in
                Button {
                    typeFilter = option.type
                } label: {
                    if typeFilter == option.type {
                        Label("\(option.type) (\(option.count))", systemImage: "checkmark")
                    } else {
                        Text("\(option.type) (\(option.count))")
                    }
                }
            }
        } label: {
            RulesFilterChip(
                title: l10n.t("native.rules.type"),
                value: typeFilter.map { "\($0) (\(typeCount(for: $0)))" } ?? l10n.t("native.rules.all"),
                maxTextWidth: 106
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(l10n.t("native.rules.type"))

        Menu {
            Button {
                policyFilter = nil
            } label: {
                if policyFilter == nil {
                    Label(l10n.t("native.rules.all"), systemImage: "checkmark")
                } else {
                    Text(l10n.t("native.rules.all"))
                }
            }
            if !policyOptions.isEmpty { Divider() }
            ForEach(policyOptions, id: \.self) { policy in
                Button {
                    policyFilter = policy
                } label: {
                    if policyFilter == policy {
                        Label(policy, systemImage: "checkmark")
                    } else {
                        Text(policy)
                    }
                }
            }
        } label: {
            RulesFilterChip(
                title: l10n.t("native.rules.policy"),
                value: policyFilter ?? l10n.t("native.rules.all"),
                maxTextWidth: 92
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(l10n.t("native.rules.policy"))

        Button {
            showProviders = true
        } label: {
            Label(l10n.t("native.rules.providers"), systemImage: "square.stack.3d.up")
        }
        .buttonStyle(.verge())

        Button {
            refresh()
        } label: {
            RulesIconButtonLabel(systemName: "arrow.clockwise", busy: isRefreshing)
        }
        .buttonStyle(.plain)
        .disabled(isRefreshing || !model.isCoreRunning)
        .opacity(isRefreshing || !model.isCoreRunning ? 0.55 : 1)
        .help(l10n.t("native.common.refresh"))
    }

    // MARK: - Empty state

    private var emptyState: some View {
        EmptyStateView(
            icon: "arrow.triangle.branch",
            title: l10n.t("native.rules.empty.title"),
            description: l10n.t("native.rules.empty.description")
        ) {
            if model.currentProfile != nil {
                Button {
                    Task { await model.restartCore() }
                } label: {
                    if model.isCoreBusy {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).scaleEffect(0.68)
                            Text(l10n.t("native.common.working"))
                        }
                    } else {
                        Label(
                            l10n.t(model.isCoreRunning ? "native.core.restart" : "native.core.start"),
                            systemImage: "play.fill"
                        )
                    }
                }
                .buttonStyle(.verge(prominent: true))
                .disabled(model.isCoreBusy)
            } else {
                Button {
                    model.selectPage(.profiles)
                } label: {
                    Label(l10n.t("native.rules.goToProfiles"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.verge(prominent: true))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.vergeCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.vergeBorder, lineWidth: 1)
        )
    }

    // MARK: - Rules table

    private var rulesCard: some View {
        VStack(spacing: 0) {
            rulesTableHeader
            Divider().opacity(0.6)
            if filteredRules.isEmpty {
                EmptyStateView(
                    icon: "line.3.horizontal.decrease.circle",
                    title: l10n.t("native.rules.noMatches"),
                    description: l10n.t("native.rules.noMatchDescription")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(filteredRules) { item in
                            RuleRow(item: item) { text in
                                model.copyToClipboard(text, toast: l10n.t("native.common.copied"))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .vergeCard(padding: 0)
    }

    private var rulesTableHeader: some View {
        HStack(spacing: 0) {
            Text("#")
                .frame(width: 44, alignment: .leading)
            Text(l10n.t("native.rules.type"))
                .frame(width: 160, alignment: .leading)
            Text(l10n.t("native.rules.payload"))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(l10n.t("native.rules.policy"))
                .frame(width: 170, alignment: .leading)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.vergeTextSecondary)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Color.vergeFillSubtle.opacity(0.7))
    }

    // MARK: - Derived data

    private struct TypeCount: Identifiable {
        let type: String
        let count: Int
        var id: String { type }
    }

    private var typeOptions: [TypeCount] {
        var tally: [String: Int] = [:]
        for rule in model.rules {
            tally[rule.type, default: 0] += 1
        }
        return tally
            .map { TypeCount(type: $0.key, count: $0.value) }
            .sorted { $0.type.localizedCaseInsensitiveCompare($1.type) == .orderedAscending }
    }

    private var policyOptions: [String] {
        Array(Set(model.rules.map(\.proxy)))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func typeCount(for type: String) -> Int {
        typeOptions.first(where: { $0.type == type })?.count ?? 0
    }

    private var filteredRules: [IndexedRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result: [IndexedRule] = []
        result.reserveCapacity(model.rules.count)
        for (offset, rule) in model.rules.enumerated() {
            if let typeFilter, rule.type.caseInsensitiveCompare(typeFilter) != .orderedSame { continue }
            if let policyFilter, rule.proxy.caseInsensitiveCompare(policyFilter) != .orderedSame { continue }
            if !query.isEmpty {
                let haystack = "\(rule.type) \(rule.payload) \(rule.proxy)".lowercased()
                if !haystack.contains(query) { continue }
            }
            result.append(IndexedRule(number: offset + 1, rule: rule))
        }
        return result
    }

    private var subtitleText: String {
        l10n.t(
            "native.rules.rulesCountLabel",
            ["filtered": "\(filteredRules.count)", "total": "\(model.rules.count)"]
        )
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            await model.refreshRules()
            isRefreshing = false
        }
    }
}

// MARK: - Row

private struct IndexedRule: Identifiable {
    let number: Int
    let rule: RuleItem
    var id: Int { number }
}

private struct RuleRow: View {
    @EnvironmentObject private var l10n: Localization
    let item: IndexedRule
    let onCopy: (String) -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(String(item.number))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.vergeTextTertiary)
                    .lineLimit(1)
                    .frame(width: 44, alignment: .leading)
                Badge(text: item.rule.type, tone: RuleStyle.typeTone(item.rule.type), compact: true)
                    .frame(width: 160, alignment: .leading)
                Text(item.rule.payload)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 12)
                Badge(text: item.rule.proxy, tone: RuleStyle.policyTone(item.rule.proxy), compact: true)
                    .frame(width: 170, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(hovering ? Color.vergeCardHover : Color.clear)
            Divider().opacity(0.32).padding(.leading, 58)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(l10n.t("native.rules.copyPayload")) { onCopy(item.rule.payload) }
            Button(l10n.t("native.rules.copyRule")) { onCopy("\(item.rule.type),\(item.rule.payload),\(item.rule.proxy)") }
            Button(l10n.t("native.rules.copyPolicy")) { onCopy(item.rule.proxy) }
        }
    }
}

private enum RuleStyle {
    static func typeTone(_ type: String) -> BadgeTone {
        let upper = type.uppercased()
        if upper == "MATCH" { return .danger }
        if upper.contains("PROCESS") || upper.contains("RULE-SET") || upper.contains("SUB-RULE") { return .purple }
        if upper.contains("DOMAIN") || upper.contains("GEOSITE") { return .accent }
        if upper.contains("IP") || upper.contains("ASN") || upper.contains("GEOIP") { return .teal }
        return .neutral
    }

    static func policyTone(_ policy: String) -> BadgeTone {
        let upper = policy.uppercased()
        if upper == "DIRECT" { return .success }
        if upper.hasPrefix("REJECT") { return .danger }
        if upper == "PASS" { return .warning }
        return .accent
    }
}

// MARK: - Chrome pieces

private struct RulesFilterChip: View {
    let title: String
    let value: String
    var maxTextWidth: CGFloat = 106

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
                .truncationMode(.tail)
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

private struct RulesIconButtonLabel: View {
    let systemName: String
    var busy = false

    var body: some View {
        ZStack {
            if busy {
                ProgressView().controlSize(.mini).scaleEffect(0.68)
            } else {
                Image(systemName: systemName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.85))
            }
        }
        .frame(width: 30, height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeFillSubtle))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.vergeBorder, lineWidth: 1))
    }
}

// MARK: - Rule providers sheet

private struct RuleProvidersSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization

    var body: some View {
        SheetChrome(title: l10n.t("rules.page.provider.dialogTitle"), width: 560) {
            VStack(spacing: 0) {
                toolbar
                Divider().opacity(0.7)
                content
            }
        }
        .task {
            await model.refreshRuleProviders()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text(l10n.t("native.rules.providers"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.vergeTextSecondary)
            Text("\(model.ruleProviders.count)")
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.vergeTextSecondary)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(Capsule().fill(Color.vergeFillSubtle))
            Spacer()
            Button {
                Task { await model.updateAllRuleProviders() }
            } label: {
                HStack(spacing: 6) {
                    if !model.updatingRuleProviders.isEmpty {
                        ProgressView().controlSize(.mini).scaleEffect(0.66)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(l10n.t("rules.page.provider.actions.updateAll"))
                }
            }
            .buttonStyle(.verge(prominent: true))
            .disabled(model.ruleProviders.isEmpty || !model.isCoreRunning || !model.updatingRuleProviders.isEmpty)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        if model.ruleProviders.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.slash")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.vergeTextTertiary)
                Text(l10n.t("native.rules.providersEmpty"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.vergeTextSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 46)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.ruleProviders) { provider in
                        RuleProviderRow(provider: provider)
                        Divider().opacity(0.5).padding(.leading, 64)
                    }
                }
            }
            .frame(height: listHeight)
        }
    }

    private var listHeight: CGFloat {
        let rows = CGFloat(model.ruleProviders.count)
        return min(max(rows * 78 + 12, 120), 430)
    }
}

private struct RuleProviderRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    let provider: RuleProvider

    private var isUpdating: Bool { model.updatingRuleProviders.contains(provider.name) }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            IconTile(systemName: "square.stack.3d.up", tint: .vergePurple, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(provider.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if hasBadges {
                    HStack(spacing: 5) {
                        if let behavior = provider.behavior, !behavior.isEmpty {
                            Badge(text: behavior.uppercased(), tone: .purple, compact: true)
                        }
                        if let format = provider.format, !format.isEmpty {
                            Badge(text: format.uppercased(), tone: .teal, compact: true)
                        }
                        if let vehicle = provider.vehicleType, !vehicle.isEmpty {
                            Badge(text: vehicle, tone: .neutral, compact: true)
                        }
                    }
                }
                HStack(spacing: 8) {
                    if let ruleCount = provider.ruleCount {
                        Text(l10n.t("native.rules.count", ["count": "\(ruleCount)"]))
                    }
                    if let updatedAt = provider.updatedAt, !updatedAt.isEmpty {
                        Text(RuleProviderRow.formatDate(updatedAt))
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Color.vergeTextSecondary)
            }
            Spacer(minLength: 8)
            Button {
                Task { await model.updateRuleProvider(name: provider.name) }
            } label: {
                if isUpdating {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini).scaleEffect(0.66)
                        Text(l10n.t("rules.page.provider.actions.update"))
                    }
                } else {
                    Text(l10n.t("rules.page.provider.actions.update"))
                }
            }
            .buttonStyle(.verge())
            .disabled(isUpdating || !model.isCoreRunning)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }

    private var hasBadges: Bool {
        let values = [provider.behavior, provider.format, provider.vehicleType]
        return values.contains { value in
            guard let value else { return false }
            return !value.isEmpty
        }
    }

    private static func formatDate(_ raw: String) -> String {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: raw) { return Format.dateTime(date) }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: raw) { return Format.dateTime(date) }
        return raw
    }
}
