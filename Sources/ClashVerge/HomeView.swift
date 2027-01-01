import Charts
import SwiftUI
import ClashVergeCore

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @State private var showHomeSettings = false
    @State private var hideUpdateBanner = false
    @State private var didRequestIP = false

    private var showProfileCard: Bool { model.verge.homeCards["profile"] ?? true }
    private var showCurrentProxy: Bool { model.verge.homeCards["current_proxy"] ?? true }
    private var showNetwork: Bool { model.verge.homeCards["network"] ?? true }
    private var showMode: Bool { model.verge.homeCards["proxy_mode"] ?? true }
    private var showTraffic: Bool { model.verge.homeCards["traffic"] ?? true }
    private var showTests: Bool { model.verge.homeCards["tests"] ?? true }
    private var showIP: Bool { model.verge.homeCards["ip"] ?? true }
    private var showClashInfo: Bool { model.verge.homeCards["clash_info"] ?? true }
    private var showSystemInfo: Bool { model.verge.homeCards["system_info"] ?? true }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(l10n.t("home.page.title")) {
                    if model.isApplyingConfig {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                            Text(l10n.t("native.common.working"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.vergeTextSecondary)
                        }
                    }
                    Button {
                        showHomeSettings = true
                    } label: {
                        Label(l10n.t("native.home.quickSettings"), systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.verge())
                }

                if let info = model.updateInfo, !hideUpdateBanner {
                    updateBanner(info)
                }

                if shouldShowCoreBanner {
                    coreBanner
                }

                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) {
                        if showProfileCard { profileCard }
                        if showNetwork { networkCard }
                        if showCurrentProxy { currentNodeCard }
                        if showTraffic { trafficCard }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)

                    VStack(spacing: 14) {
                        if showMode { modeCard }
                        if showTests { testsCard }
                        if showIP { ipCard }
                        if showClashInfo { clashInfoCard }
                        if showSystemInfo { systemInfoCard }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: 1400)
            .frame(maxWidth: .infinity)
        }
        .background(Color.vergeCanvas)
        .sheet(isPresented: $showHomeSettings) {
            HomeSettingsSheet()
                .environmentObject(model)
                .environmentObject(l10n)
        }
        .task(id: showIP) {
            guard showIP else { return }
            if !didRequestIP { didRequestIP = true }
            if model.ipInfo == nil { await model.refreshPublicIP() }
        }
    }

    private var shouldShowCoreBanner: Bool {
        if model.currentProfile == nil && !model.isCoreRunning { return false }
        switch model.coreState {
        case .failed, .stopped: return !model.isCoreRunning
        default: return false
        }
    }

    // MARK: Banners

    private func updateBanner(_ info: UpdateInfo) -> some View {
        HStack(spacing: 11) {
            IconTile(systemName: "sparkles", tint: .vergeAccent, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.t("native.settings.verge.updateAvailable", ["version": info.version]))
                    .font(.system(size: 13, weight: .semibold))
                if !info.name.isEmpty {
                    Text(info.name)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button(l10n.t("native.settings.verge.openRelease")) {
                model.openReleasePage()
            }
            .buttonStyle(.verge(prominent: true))
            Button {
                withAnimation { hideUpdateBanner = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
        }
        .vergeCard(padding: 12, radius: 12)
    }

    private var coreBanner: some View {
        let missing = model.corePath.isEmpty
        return HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: missing ? "shippingbox" : "exclamationmark.triangle", tint: .vergeWarning, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t(missing ? "native.core.missing.title" : "native.core.failed"))
                    .font(.system(size: 14, weight: .semibold))
                Text(coreBannerMessage(missing: missing))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.vergeTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(missing ? 4 : 6)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 10)
            VStack(alignment: .trailing, spacing: 8) {
                Button(l10n.t("native.core.chooseBinary")) {
                    Task { await model.chooseCoreBinary() }
                }
                .buttonStyle(.verge())
                if model.currentProfile != nil {
                    Button(model.isCoreRunning ? l10n.t("native.core.restart") : l10n.t("native.core.start")) {
                        Task { await model.startCore(showErrors: true) }
                    }
                    .buttonStyle(.verge(prominent: true))
                    .disabled(model.isCoreBusy)
                }
            }
        }
        .vergeCard(padding: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.vergeWarning.opacity(0.25), lineWidth: 1)
        )
    }

    private func coreBannerMessage(missing: Bool) -> String {
        if missing {
            return l10n.t("native.core.missing.description")
        }
        if let message = model.coreFailureMessage, !message.isEmpty {
            return message
        }
        return l10n.t("native.core.notRunning")
    }

    // MARK: Left column cards

    private var profileCard: some View {
        HomeCard(title: l10n.t("native.home.activeProfile"), icon: "doc.text", tint: .vergeAccent, trailing: {
            Button(l10n.t("native.home.manageProfiles")) {
                model.currentPage = .profiles
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.vergeAccent)
        }) {
            if let profile = model.currentProfile {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .center, spacing: 11) {
                        IconTile(systemName: profile.type == .remote ? "cloud" : "doc", tint: profile.type == .remote ? .vergeAccent : .vergeTeal, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Badge(text: l10n.t(profile.type == .remote ? "profiles.modals.profileForm.types.remote" : "profiles.modals.profileForm.types.local"), tone: profile.type == .remote ? .accent : .teal, compact: true)
                                if let desc = profile.desc, !desc.isEmpty {
                                    Text(desc)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.vergeTextSecondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        Spacer(minLength: 6)
                        if profile.type == .remote {
                            Button {
                                Task { await model.updateProfile(uid: profile.uid) }
                            } label: {
                                if model.updatingProfileUIDs.contains(profile.uid) {
                                    ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 30, height: 24)
                                } else {
                                    Label(l10n.t("native.home.updateProfile"), systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .buttonStyle(.verge())
                            .disabled(model.updatingProfileUIDs.contains(profile.uid))
                        }
                    }

                    if let extra = profile.extra, extra.total > 0 {
                        usageView(extra: extra, profile: profile)
                    }

                    HStack(spacing: 14) {
                        if let updated = profile.updated {
                            Label(Format.relative(Date(timeIntervalSince1970: TimeInterval(updated))), systemImage: "clock")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.vergeTextTertiary)
                        }
                        if let next = nextUpdateDate(profile) {
                            Label("\(l10n.t("native.profiles.nextUpdate")) \(Format.relative(next))", systemImage: "calendar.badge.clock")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.vergeTextTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(l10n.t("native.home.noProfile.title"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(l10n.t("native.home.noProfile.description"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.vergeTextSecondary)
                    Button(l10n.t("native.home.importProfile")) {
                        model.currentPage = .profiles
                        model.commandRequest = CommandRequest(kind: .importProfile)
                    }
                    .buttonStyle(.verge(prominent: true))
                }
            }
        }
    }

    private func nextUpdateDate(_ profile: ProfileItem) -> Date? {
        guard profile.type == .remote, profile.option?.allowAutoUpdate ?? true,
              let interval = profile.option?.updateInterval, interval > 0,
              let updated = profile.updated else { return nil }
        let clamped = min(interval, ProfileUpdateLimits.maxIntervalMinutes)
        return Date(timeIntervalSince1970: TimeInterval(updated) + TimeInterval(clamped) * 60)
    }

    private func usageView(extra: ProfileExtra, profile: ProfileItem) -> some View {
        let used = extra.upload + extra.download
        let fraction = extra.total > 0 ? min(1, Double(used) / Double(extra.total)) : 0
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
                Text(expiryText(extra.expire))
                    .font(.system(size: 11))
                    .foregroundStyle(expiryColor(extra.expire))
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.vergeFillSubtle))
    }

    private func expiryText(_ expire: Int) -> String {
        guard expire > 0 else { return l10n.t("native.profiles.neverExpires") }
        let date = Date(timeIntervalSince1970: TimeInterval(expire))
        let days = Int(date.timeIntervalSinceNow / 86400)
        if days < 0 { return l10n.t("native.profiles.expired") }
        return "\(l10n.t("native.profiles.expires")) \(Format.dateTime(date)) · \(l10n.t("native.home.daysLeft", ["count": String(max(0, days))]))"
    }

    private func expiryColor(_ expire: Int) -> Color {
        guard expire > 0 else { return .vergeTextTertiary }
        let days = Int(Date(timeIntervalSince1970: TimeInterval(expire)).timeIntervalSinceNow / 86400)
        if days < 0 { return .vergeDanger }
        if days < 7 { return .vergeWarning }
        return .vergeTextTertiary
    }

    private var networkCard: some View {
        HomeCard(title: l10n.t("native.home.networkSettings"), icon: "network", tint: .vergeTeal) {
            VStack(spacing: 0) {
                HStack(spacing: 11) {
                    IconTile(systemName: "network", tint: .vergeAccent, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.t("native.home.systemProxy"))
                            .font(.system(size: 13, weight: .medium))
                        Text(l10n.t(model.verge.enableSystemProxy ? "home.components.proxyTun.status.systemProxyEnabled" : "home.components.proxyTun.status.systemProxyDisabled"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.vergeTextSecondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.verge.enableSystemProxy },
                        set: { value in Task { await model.setSystemProxy(value) } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(.vergeAccent)
                    .disabled((!model.isCoreRunning && !model.verge.enableSystemProxy) || model.isApplyingConfig)
                    .accessibilityLabel(l10n.t("native.home.systemProxy"))
                }
                .padding(.bottom, 10)
                Divider().opacity(0.55)
                HStack(spacing: 11) {
                    IconTile(systemName: "lock.shield", tint: .vergePurple, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.t("native.home.tunMode"))
                            .font(.system(size: 13, weight: .medium))
                        Text(l10n.t(model.verge.enableTunMode ? "home.components.proxyTun.status.tunModeEnabled" : "home.components.proxyTun.status.tunModeDisabled"))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.vergeTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if model.isCoreBusy || model.isApplyingConfig {
                        ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 30)
                    } else {
                        Toggle("", isOn: Binding(
                            get: { model.verge.enableTunMode },
                            set: { value in Task { await model.setTunMode(value) } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(.vergeAccent)
                        .disabled(!model.isCoreRunning && !model.verge.enableTunMode)
                        .accessibilityLabel(l10n.t("native.home.tunMode"))
                    }
                }
                .padding(.top, 10)
            }
            HStack(spacing: 8) {
                Label("\(l10n.t("native.home.mixedPort")) \(model.clash.mixedPort)", systemImage: "arrow.left.arrow.right")
                Spacer()
                if let service = model.primaryNetworkService {
                    Label(service, systemImage: "wifi")
                        .lineLimit(1)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.vergeTextTertiary)
        }
    }

    private var currentNodeCard: some View {
        HomeCard(title: l10n.t("home.components.currentProxy.title"), icon: "point.3.connected.trianglepath.dotted", tint: .vergePurple, trailing: {
            Button {
                model.currentPage = .proxies
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.vergeTextTertiary)
            }
            .buttonStyle(.plain)
            .help(l10n.t("layout.components.navigation.tabs.proxies"))
        }) {
            if let info = model.currentNode {
                HStack(spacing: 11) {
                    IconTile(systemName: "globe.americas.fill", tint: .vergePurple, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(info.node)
                            .font(.system(size: 14.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            Badge(text: info.group, tone: .purple, icon: "square.stack.3d.up", compact: true)
                            if let type = model.proxySnapshot.proxies[info.node]?.type, !type.isEmpty {
                                Badge(text: type, tone: .neutral, compact: true)
                            }
                        }
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 6) {
                        if let state = model.proxyDelays[info.node] {
                            DelayBadgeView(state: state)
                        } else if let delay = info.delay {
                            DelayBadgeView(state: .success(delay))
                        }
                        let builtinPolicy = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"].contains(info.node)
                        if !builtinPolicy {
                            Button {
                                Task { await model.testDelay(name: info.node) }
                            } label: {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .frame(width: 26, height: 24)
                            }
                            .buttonStyle(.verge())
                            .help(l10n.t("home.components.currentProxy.actions.refreshDelay"))
                            .disabled(model.proxyDelays[info.node]?.isTesting == true || !model.isCoreRunning)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Text(l10n.t("home.components.currentProxy.labels.noActiveNode"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.vergeTextSecondary)
                    Spacer()
                    if model.isCoreRunning {
                        Button(l10n.t("shared.actions.refresh")) {
                            Task { await model.refreshProxies() }
                        }
                        .buttonStyle(.verge())
                    }
                }
            }
        }
    }

    private var trafficCard: some View {
        HomeCard(title: l10n.t("native.home.traffic"), icon: "chart.xyaxis.line", tint: .vergeAccent) {
            if !model.verge.trafficGraph {
                Text(l10n.t("native.home.trafficHidden"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.vergeTextSecondary)
            }
            speedSummary
            if model.verge.trafficGraph {
                trafficChart
                    .frame(height: 138)
                HStack(spacing: 14) {
                    legendDot(color: .vergeAccent, label: l10n.t("home.components.traffic.legends.download"))
                    legendDot(color: .vergeTeal, label: l10n.t("home.components.traffic.legends.upload"))
                    Spacer()
                    Text(l10n.t("home.components.traffic.legends.download") + " / " + l10n.t("home.components.traffic.legends.upload"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.vergeTextTertiary)
                }
            }
            Divider().opacity(0.55)
            HStack(spacing: 8) {
                miniMetric(icon: "network", title: l10n.t("home.components.traffic.metrics.activeConnections"), value: "\(model.connections.connections.count)", tint: .vergeAccent)
                if model.verge.enableMemoryUsage {
                    miniMetric(icon: "memorychip", title: l10n.t("home.components.traffic.metrics.memoryUsage"), value: model.memory.inUse > 0 ? Format.memory(model.memory.inUse) : "—", tint: .vergePurple)
                }
                miniMetric(icon: "list.bullet.rectangle", title: l10n.t("native.home.rulesCount"), value: "\(model.rules.count)", tint: .vergeTeal)
            }
        }
    }

    private var speedSummary: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.vergeAccent)
                    Text(l10n.t("home.components.traffic.metrics.downloadSpeed"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
                Text(Format.speed(model.traffic.download))
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle().fill(Color.vergeBorder).frame(width: 1, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.vergeTeal)
                    Text(l10n.t("home.components.traffic.metrics.uploadSpeed"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
                Text(Format.speed(model.traffic.upload))
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var trafficChart: some View {
        let history = model.trafficHistory
        let maxValue = max(1024, history.map { max($0.download, $0.upload) }.max() ?? 1024)
        return Chart {
            ForEach(history) { point in
                AreaMark(
                    x: .value("Time", point.date),
                    y: .value("Download", point.download)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.vergeAccent.opacity(0.26), Color.vergeAccent.opacity(0.01)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.catmullRom)
            }
            ForEach(history) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value("Download", point.download)
                )
                .foregroundStyle(Color.vergeAccent)
                .lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.catmullRom)
            }
            ForEach(history) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value("Upload", point.upload)
                )
                .foregroundStyle(Color.vergeTeal)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.catmullRom)
            }
        }
        .chartYScale(domain: 0...maxValue)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.vergeBorder)
                AxisValueLabel {
                    if let number = value.as(Int.self) {
                        Text(Format.menuBarSpeed(number))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.vergeTextTertiary)
                    }
                }
            }
        }
        .overlay(alignment: .center) {
            if history.count < 2 {
                Text(model.isCoreRunning ? l10n.t("native.home.traffic") : l10n.t("native.core.notRunning"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.vergeTextTertiary)
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.vergeTextSecondary)
        }
    }

    private func miniMetric(icon: String, title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.vergeTextTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(value)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.vergeFillSubtle))
    }

    // MARK: Right column cards

    private var modeCard: some View {
        HomeCard(title: l10n.t("native.home.mode"), icon: "arrow.triangle.branch", tint: .vergeWarning) {
            HStack(spacing: 8) {
                ForEach(ClashMode.allCases) { mode in
                    Button {
                        Task { await model.switchMode(mode) }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: mode.systemImage)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(model.proxyMode == mode ? Color.vergeAccent : Color.vergeTextSecondary)
                            Text(l10n.t(mode.titleKey))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(model.proxyMode == mode ? Color.primary : Color.vergeTextSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 64)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(model.proxyMode == mode ? Color.vergeAccent.opacity(0.11) : Color.vergeFillSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(model.proxyMode == mode ? Color.vergeAccent.opacity(0.55) : Color.vergeBorder, lineWidth: model.proxyMode == mode ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.isCoreRunning)
                }
            }
            Text(l10n.t(model.proxyMode.descriptionKey))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.vergeTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var testsCard: some View {
        HomeCard(title: l10n.t("native.home.websiteTests"), icon: "checkmark.seal", tint: .vergeSuccess, trailing: {
            HStack(spacing: 8) {
                if !model.verge.testList.isEmpty {
                    Button(l10n.t("native.home.testAll")) {
                        for item in model.verge.testList {
                            Task { await model.testUnlock(providerID: item.uid) }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.vergeAccent)
                    .disabled(!model.unlockRunning.isEmpty)
                }
                Button(l10n.t("layout.components.navigation.tabs.unlock")) {
                    model.currentPage = .unlock
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.vergeAccent)
            }
        }) {
            if model.verge.testList.isEmpty {
                HStack(spacing: 9) {
                    Image(systemName: "globe")
                        .foregroundStyle(Color.vergeTextTertiary)
                    Text(l10n.t("native.home.noCustomTests"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.vergeTextSecondary)
                    Spacer()
                    Button(l10n.t("native.tests.addCustom")) {
                        model.currentPage = .unlock
                    }
                    .buttonStyle(.verge())
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.verge.testList.prefix(5).enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 9) {
                            Text(item.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            if model.unlockRunning.contains(item.uid) {
                                ProgressView().controlSize(.mini).scaleEffect(0.7)
                            } else if let result = model.unlockResults[item.uid] {
                                homeUnlockBadge(result.status)
                            } else {
                                Badge(text: l10n.t("native.tests.noResults"), tone: .neutral, compact: true)
                            }
                            Button {
                                Task { await model.testUnlock(providerID: item.uid) }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .frame(width: 24, height: 22)
                            }
                            .buttonStyle(.verge())
                            .disabled(model.unlockRunning.contains(item.uid))
                        }
                        .padding(.vertical, 7)
                        if index < min(model.verge.testList.count, 5) - 1 { Divider().opacity(0.5) }
                    }
                }
            }
        }
    }

    private func homeUnlockBadge(_ status: UnlockStatus) -> some View {
        let tone: BadgeTone
        switch status {
        case .yes, .completed, .originalsOnly: tone = .success
        case .no, .disallowedIsp, .noDisney, .unsupportedRegion: tone = .danger
        case .risky, .failed, .failedNetwork: tone = .warning
        case .pending: tone = .neutral
        }
        return Badge(text: l10n.t("tests.statuses.test.\(status.rawValue)"), tone: tone, compact: true)
    }

    private var ipCard: some View {
        HomeCard(title: l10n.t("native.home.ipInformation"), icon: "location", tint: .vergeTeal, trailing: {
            Button {
                Task { await model.refreshPublicIP() }
            } label: {
                if model.ipLoading {
                    ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 22, height: 22)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.vergeTextSecondary)
                        .frame(width: 22, height: 22)
                }
            }
            .buttonStyle(.plain)
            .disabled(model.ipLoading)
            .help(l10n.t("native.home.refreshIP"))
        }) {
            if model.ipLoading && model.ipInfo == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l10n.t("native.home.ipLoading"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.vergeTextSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            } else if let info = model.ipInfo {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(info.ip)
                            .font(.system(size: 19, weight: .semibold, design: .monospaced))
                            .textSelection(.enabled)
                        Button {
                            model.copyToClipboard(info.ip, toast: l10n.t("native.common.copied"))
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.vergeTextSecondary)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        if let country = info.country, !country.isEmpty {
                            Badge(text: country, tone: .teal, icon: "mappin.and.ellipse")
                        }
                    }
                    Divider().opacity(0.5)
                    let location = [info.city, info.region, info.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
                    if !location.isEmpty {
                        InfoRow(label: l10n.t("home.components.ipInfo.labels.location"), value: location)
                    }
                    if let org = info.org, !org.isEmpty {
                        InfoRow(label: l10n.t("home.components.ipInfo.labels.org"), value: org)
                    }
                    if let timezone = info.timezone, !timezone.isEmpty {
                        InfoRow(label: l10n.t("home.components.ipInfo.labels.timezone"), value: timezone)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "location.slash")
                        .foregroundStyle(Color.vergeTextTertiary)
                    Text(l10n.t("native.home.ipFailed"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.vergeTextSecondary)
                    Spacer()
                    Button(l10n.t("native.common.retry")) {
                        Task { await model.refreshPublicIP() }
                    }
                    .buttonStyle(.verge())
                }
            }
        }
    }

    private var clashInfoCard: some View {
        HomeCard(title: l10n.t("native.home.clashInfo"), icon: "bolt.horizontal.circle", tint: .vergePurple) {
            VStack(spacing: 1) {
                InfoRow(label: l10n.t("native.home.coreVersion"), value: model.coreVersion.isEmpty ? "—" : "mihomo \(model.coreVersion)", monospaced: true)
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("native.home.mixedPort"), value: String(model.clash.mixedPort), monospaced: true)
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("native.home.controller"), value: "\(model.effectiveControllerHost):\(model.clash.controllerPort)", monospaced: true)
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("native.home.rulesCount"), value: model.rules.isEmpty && !model.isCoreRunning ? "—" : "\(model.rules.count)", monospaced: true)
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("home.components.systemInfo.fields.runningMode"), value: l10n.t("native.home.sidecarMode"))
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("native.home.uptime"), value: model.uptime.map(Format.uptime) ?? "—", monospaced: true)
            }
        }
    }

    private var systemInfoCard: some View {
        HomeCard(title: l10n.t("native.home.systemInfo"), icon: "desktopcomputer", tint: .vergeTextSecondary) {
            VStack(spacing: 1) {
                InfoRow(label: l10n.t("native.home.operatingSystem"), value: model.systemInfo.osVersion, monospaced: true)
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("native.home.runningMode"), value: l10n.t("native.home.sidecarMode"))
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("native.home.autoLaunch"), value: l10n.t(model.launchAtLoginEnabled ? "shared.statuses.enabled" : "shared.statuses.disabled"))
                Divider().opacity(0.4)
                InfoRow(label: l10n.t("native.home.version"), value: "v\(ClashDefaults.appVersion)", monospaced: true)
                if !model.corePath.isEmpty {
                    Divider().opacity(0.4)
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("native.core.binaryLabel"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.vergeTextSecondary)
                            Text(model.corePath)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Color.vergeTextSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 4)
                        Button {
                            model.copyToClipboard(model.corePath, toast: l10n.t("native.common.copied"))
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.vergeTextSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 5)
                }
            }
        }
    }
}

// MARK: - Home card container

struct HomeCard<Content: View, Trailing: View>: View {
    let title: String
    let icon: String
    var tint: Color = .vergeAccent
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    init(title: String, icon: String, tint: Color = .vergeAccent, @ViewBuilder trailing: @escaping () -> Trailing, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                IconTile(systemName: icon, tint: tint, size: 26)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer(minLength: 6)
                trailing()
            }
            content()
        }
        .vergeCard(padding: 15)
    }
}

extension HomeCard where Trailing == EmptyView {
    init(title: String, icon: String, tint: Color = .vergeAccent, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, icon: icon, tint: tint, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Home settings sheet

struct HomeSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var l10n: Localization
    @Environment(\.dismiss) private var dismiss

    private let cards: [(key: String, titleKey: String, icon: String)] = [
        ("profile", "native.home.cards.profile", "doc.text"),
        ("current_proxy", "native.home.cards.currentProxy", "point.3.connected.trianglepath.dotted"),
        ("network", "native.home.cards.network", "network"),
        ("proxy_mode", "native.home.cards.proxyMode", "arrow.triangle.branch"),
        ("traffic", "native.home.cards.traffic", "chart.xyaxis.line"),
        ("tests", "native.home.cards.tests", "checkmark.seal"),
        ("ip", "native.home.cards.ip", "location"),
        ("clash_info", "native.home.cards.clashInfo", "bolt.horizontal.circle"),
        ("system_info", "native.home.cards.systemInfo", "desktopcomputer"),
    ]

    var body: some View {
        SheetChrome(title: l10n.t("native.home.quickSettings"), width: 430) {
            VStack(spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.element.key) { index, card in
                    SettingRow(title: l10n.t(card.titleKey), icon: card.icon, showDivider: index < cards.count - 1) {
                        Toggle("", isOn: Binding(
                            get: { model.verge.homeCards[card.key] ?? true },
                            set: { value in
                                var copy = model.verge
                                copy.homeCards[card.key] = value
                                Task { await model.commitVerge(copy) }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(.vergeAccent)
                        .accessibilityLabel(l10n.t(card.titleKey))
                    }
                    .padding(.horizontal, 22)
                }
            }
            SheetFooter(primaryTitle: l10n.t("native.common.done"), showCancel: false, onCancel: { dismiss() }, onPrimary: { dismiss() })
        }
    }
}
