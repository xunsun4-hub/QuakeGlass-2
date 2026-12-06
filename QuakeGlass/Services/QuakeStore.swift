import Foundation
import Observation

/// 应用的数据中心：定时拉取地震数据、在数据源之间切换、决定是否发通知。
/// 界面通过 SwiftUI 的环境拿到它，并随它的变化自动刷新。
@MainActor
@Observable
final class QuakeStore {
    /// 当前数据源返回的全部地震，按时间从新到旧排列。
    private(set) var quakes: [Earthquake] = []
    /// 当前实际在用的数据源；还没有成功加载时为 nil。
    private(set) var activeSource: QuakeSource?
    /// 最近一次成功更新的时间。
    private(set) var lastUpdated: Date?
    private(set) var isLoading = false
    /// 全部数据源都失败时的说明。
    private(set) var errorMessage: String?
    /// “自动”模式下首选数据源失败、改用后备数据源时的说明。
    private(set) var fallbackNote: String?
    /// 当前选中的地震。
    var selectedID: String?
    /// 尚未被用户确认的重要警告（新的在前）。
    private(set) var pendingAlerts: [Earthquake] = []

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var seenIDs: Set<String> = []
    /// seenIDs 对应的“数据源”。数据源一变就重新建立基线，避免把旧记录当成新地震来通知。
    @ObservationIgnored private var baselineSource: QuakeSource?
    private let defaults: UserDefaults
    private let providers: [QuakeSource: any EarthquakeProvider]

    /// 只为发震时刻在这个时间以内的新记录发通知，避免补录的旧记录打扰用户。
    private static let notifyMaxAge: TimeInterval = 6 * 3600

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.providers = [
            .cenc: CENCProvider(),
            .usgs: USGSProvider(),
        ]
        Notifier.shared.onOpenQuake = { [weak self] id in
            self?.selectedID = id
        }
    }

    /// 当前选中的地震。
    var selectedQuake: Earthquake? {
        guard let selectedID else { return nil }
        return quakes.first { $0.id == selectedID }
    }

    /// 开始定时刷新。重复调用没有副作用。
    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let seconds = self.refreshInterval
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    /// 刷新间隔（秒），不允许短于 60 秒，避免给数据源服务器造成不必要的压力。
    private var refreshInterval: Double {
        max(60, defaults.double(forKey: PrefKey.refreshSeconds))
    }

    private var sourceMode: SourceMode {
        SourceMode(rawValue: defaults.string(forKey: PrefKey.sourceMode) ?? "") ?? PrefDefault.sourceMode
    }

    private var timeRange: TimeRange {
        TimeRange(rawValue: defaults.string(forKey: PrefKey.timeRange) ?? "") ?? PrefDefault.timeRange
    }

    /// 立即拉取一次数据。
    func refresh() async {
        if isLoading { return }
        isLoading = true
        defer { isLoading = false }

        let range = timeRange
        var failures: [String] = []

        for source in sourceMode.order {
            guard let provider = providers[source] else { continue }
            do {
                let list = try await provider.fetch(range: range)
                apply(list, from: source, failures: failures)
                return
            } catch {
                failures.append("\(source.shortName)：\(Network.describe(error))")
            }
        }

        errorMessage = failures.isEmpty ? "没有可用的数据源" : failures.joined(separator: "；")
    }

    private func apply(_ list: [Earthquake], from source: QuakeSource, failures: [String]) {
        let isBaseline = (baselineSource != source)
        let fresh: [Earthquake] = isBaseline ? [] : list.filter { !seenIDs.contains($0.id) }

        if isBaseline {
            seenIDs = []
            baselineSource = source
        }
        seenIDs.formUnion(list.map(\.id))

        quakes = list
        activeSource = source
        lastUpdated = Date()
        errorMessage = nil
        fallbackNote = failures.isEmpty ? nil : "\(failures.joined(separator: "；"))，已改用\(source.shortName)"

        if let selectedID, !list.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }

        notify(about: fresh)
    }

    private func notify(about fresh: [Earthquake]) {
        guard !fresh.isEmpty else { return }
        let rules = NotifyRules.current(from: defaults)
        let now = Date()
        var hasMajor = false
        for quake in fresh {
            guard now.timeIntervalSince(quake.time) <= QuakeStore.notifyMaxAge else { continue }
            let level = rules.level(for: quake)
            guard level != .none else { continue }
            Notifier.shared.post(quake: quake, distanceKm: rules.distanceKm(to: quake), level: level)
            if level == .major {
                hasMajor = true
                pendingAlerts.removeAll { $0.id == quake.id }
                pendingAlerts.insert(quake, at: 0)
            }
        }
        if hasMajor {
            Notifier.shared.playAlarm()
            Notifier.shared.requestAttention()
        }
    }

    /// 用户已看到某条重要警告。
    func acknowledgeAlert(_ id: String) {
        pendingAlerts.removeAll { $0.id == id }
    }

    /// 用户已看到全部重要警告。
    func acknowledgeAllAlerts() {
        pendingAlerts = []
    }

    /// 数据是否已经过期：超过三个刷新周期（至少 5 分钟）没有成功更新。
    var isStale: Bool {
        guard let lastUpdated else { return false }
        return Date().timeIntervalSince(lastUpdated) > max(300, refreshInterval * 3)
    }

    /// 状态栏文字，例：“中国地震台网中心 · 19:32 更新”
    var statusLine: String {
        guard let source = activeSource, let lastUpdated else {
            return isLoading ? "正在加载…" : "尚未加载数据"
        }
        return "\(source.fullName) · \(Fmt.clock.string(from: lastUpdated)) 更新"
    }
}
