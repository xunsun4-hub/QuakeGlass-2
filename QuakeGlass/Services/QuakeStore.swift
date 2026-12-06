import Foundation
import CoreLocation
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
    /// 每个数据源已经见过的记录编号。某个数据源第一次取到数据时只建立基线、不发通知，
    /// 避免把启动前就有的旧记录当成新地震。
    @ObservationIgnored private var seenIDs: [QuakeSource: Set<String>] = [:]
    /// 已经发过通知的地震（发震时刻与震中）。用来避免同一次地震重复提醒：
    /// 来源修订了参数、或者在两个数据源之间切换时，同一次地震的编号会不一样。
    @ObservationIgnored private var notified: [(time: Date, latitude: Double, longitude: Double)] = []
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
                let result = try await provider.fetch(range: range)
                apply(result, from: source, failures: failures)
                return
            } catch {
                failures.append("\(source.shortName)：\(Network.describe(error))")
            }
        }

        errorMessage = failures.isEmpty ? "没有可用的数据源" : failures.joined(separator: "；")
    }

    private func apply(_ result: FetchResult, from source: QuakeSource, failures: [String]) {
        let list = result.quakes
        var fresh: [Earthquake] = []
        if let known = seenIDs[source] {
            fresh = list.filter { !known.contains($0.id) }
        }
        seenIDs[source, default: []].formUnion(list.map(\.id))

        quakes = list
        activeSource = source
        lastUpdated = Date()
        errorMessage = nil

        var notes: [String] = []
        if !failures.isEmpty {
            notes.append("\(failures.joined(separator: "；"))，已改用\(source.shortName)")
        }
        if let note = result.note {
            notes.append(note)
        }
        fallbackNote = notes.isEmpty ? nil : notes.joined(separator: "。")

        if let selectedID, !list.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }

        notify(about: fresh)
    }

    /// 两条记录是否很可能是同一次地震：发震时刻相差不到 2 分钟，震中相距不到 300 公里。
    nonisolated static func isSameEvent(time: Date, latitude: Double, longitude: Double,
                            asTime otherTime: Date, latitude otherLatitude: Double, longitude otherLongitude: Double) -> Bool {
        guard abs(time.timeIntervalSince(otherTime)) <= 120 else { return false }
        let here = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let there = CLLocationCoordinate2D(latitude: otherLatitude, longitude: otherLongitude)
        return Geo.distanceKm(from: here, to: there) <= 300
    }

    private func wasNotified(_ quake: Earthquake) -> Bool {
        notified.contains { entry in
            QuakeStore.isSameEvent(time: quake.time, latitude: quake.latitude, longitude: quake.longitude,
                                   asTime: entry.time, latitude: entry.latitude, longitude: entry.longitude)
        }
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
            guard !wasNotified(quake) else { continue }
            notified.append((time: quake.time, latitude: quake.latitude, longitude: quake.longitude))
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
        // 只需要记住最近一段时间发过的通知。
        let horizon = now.addingTimeInterval(-2 * QuakeStore.notifyMaxAge)
        notified.removeAll { $0.time < horizon }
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
