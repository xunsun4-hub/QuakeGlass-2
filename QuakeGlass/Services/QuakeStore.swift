import Foundation
import CoreLocation
import Observation

/// 应用的数据中心：定时向启用的各个数据来源取数据、合并同一次地震、决定是否发通知。
/// 界面通过 SwiftUI 的环境拿到它，并随它的变化自动刷新。
@MainActor
@Observable
final class QuakeStore {
    /// 合并后的全部地震，按时间从新到旧排列。
    private(set) var quakes: [Earthquake] = []
    /// 最近一次刷新时成功取到数据的来源。
    private(set) var activeSources: [QuakeSource] = []
    /// 最近一次成功更新的时间。
    private(set) var lastUpdated: Date?
    private(set) var isLoading = false
    /// 全部数据来源都失败（或一个都没启用）时的说明。
    private(set) var errorMessage: String?
    /// 需要让用户知道的情况：哪些来源这次没取到、哪些来源的记录没取全。
    private(set) var fallbackNote: String?

    /// 当前选中的地震。
    var selectedID: String?

    /// 尚未被用户确认的重要警告（新的在前）。
    private(set) var pendingAlerts: [Earthquake] = []

    /// 每次成功刷新之后调用（用于主动服务）。
    @ObservationIgnored var onRefreshed: (() -> Void)?
    /// 为某次新地震发出提醒之后调用（用于主动服务）。
    @ObservationIgnored var onAlert: ((Earthquake, AlertLevel) -> Void)?

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// 每个数据来源已经见过的记录编号。某个来源第一次取到数据时只建立基线、不发通知，
    /// 避免把启动前就有的旧记录当成新地震。
    @ObservationIgnored private var seenIDs: [QuakeSource: Set<String>] = [:]
    /// 已经发过通知的地震（发震时刻与震中）。用来避免同一次地震重复提醒：
    /// 不同机构对同一次地震的编号不一样，来源修订参数后编号也可能变化。
    @ObservationIgnored private var notified: [(time: Date, latitude: Double, longitude: Double)] = []
    /// 各来源最近一次取回的记录，以及取回的时间和当时的时间范围。
    @ObservationIgnored private var cache: [QuakeSource: (quakes: [Earthquake], note: String?, at: Date, range: TimeRange)] = [:]
    /// 各来源上一次成功取数据时，请求覆盖的起始时间。只有发震时刻不早于它、而上次又没有的记录才算新地震：
    /// 切换到更长的时间范围时，多出来的旧记录不会被当成新地震。
    @ObservationIgnored private var coveredSince: [QuakeSource: Date] = [:]
    /// 某个来源取数据失败时，它上一次的结果最多再沿用这么久。
    private static let cacheLifetime: TimeInterval = 30 * 60

    private let defaults: UserDefaults

    /// 只为发震时刻在这个时间以内的新记录发通知，避免补录的旧记录打扰用户。
    private static let notifyMaxAge: TimeInterval = 6 * 3600

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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

    /// 当前启用的数据来源。
    var enabledSources: [QuakeSource] {
        SourceSelection.current(from: defaults)
    }

    private var timeRange: TimeRange {
        TimeRange(rawValue: defaults.string(forKey: PrefKey.timeRange) ?? "") ?? PrefDefault.timeRange
    }

    /// 立即向启用的各个来源取一次数据。force 为 true 时不使用缓存。
    func refresh(force: Bool = false) async {
        if isLoading { return }
        isLoading = true
        defer { isLoading = false }

        let range = timeRange
        let sources = enabledSources
        guard !sources.isEmpty else {
            quakes = []
            activeSources = []
            fallbackNote = nil
            errorMessage = "没有启用任何数据来源，请到“设置 › 数据”里至少选一个。"
            return
        }

        // 还没到最短间隔的来源直接用上一次的结果；其余的同时去取。
        let now = Date()
        var due: [QuakeSource] = []
        for source in sources {
            if !force, let cached = cache[source], cached.range == range,
               now.timeIntervalSince(cached.at) < source.minimumInterval {
                continue
            }
            due.append(source)
        }

        var outcomes: [QuakeSource: Result<FetchResult, Error>] = [:]
        await withTaskGroup(of: (QuakeSource, Result<FetchResult, Error>).self) { group in
            for source in due {
                group.addTask {
                    do {
                        let result = try await ProviderFactory.provider(for: source).fetch(range: range)
                        return (source, .success(result))
                    } catch {
                        return (source, .failure(error))
                    }
                }
            }
            for await (source, outcome) in group {
                outcomes[source] = outcome
            }
        }

        var failures: [String] = []
        var freshIDs: Set<String> = []
        for source in due {
            switch outcomes[source] {
            case .success(let result):
                if let known = seenIDs[source], let windowStart = coveredSince[source] {
                    for quake in result.quakes where !known.contains(quake.id) && quake.time >= windowStart {
                        freshIDs.insert(quake.id)
                    }
                }
                seenIDs[source, default: []].formUnion(result.quakes.map(\.id))
                cache[source] = (quakes: result.quakes, note: result.note, at: now, range: range)
                coveredSince[source] = range.cutoff(now: now)
            case .failure(let error):
                failures.append("\(source.shortName)：\(Network.describe(error))")
                // 这次失败了：之前取到过同一时间范围、而且不太旧的数据先继续用，否则不再显示。
                if let cached = cache[source],
                   cached.range != range || now.timeIntervalSince(cached.at) > QuakeStore.cacheLifetime {
                    cache[source] = nil
                }
            case .none:
                break
            }
        }

        var records: [Earthquake] = []
        var succeeded: [QuakeSource] = []
        var notes: [String] = []
        for source in sources {
            guard let cached = cache[source] else { continue }
            records.append(contentsOf: cached.quakes)
            succeeded.append(source)
            if let note = cached.note { notes.append(note) }
        }

        guard !succeeded.isEmpty else {
            errorMessage = "数据获取失败（\(failures.joined(separator: "；"))）。将在下次刷新时重试。"
            return
        }

        let merged = QuakeMerger.merge(records)
        quakes = merged
        activeSources = succeeded
        lastUpdated = now
        errorMessage = nil
        if !failures.isEmpty {
            notes.insert("这次没取到：\(failures.joined(separator: "；"))", at: 0)
        }
        fallbackNote = notes.isEmpty ? nil : notes.joined(separator: "。")

        if let selectedID, !merged.contains(where: { $0.id == selectedID }) {
            // 主记录换成了另一家机构时编号会变，这时沿着其他机构的编号找回同一次地震。
            self.selectedID = merged.first { $0.alternates.contains { $0.id == selectedID } }?.id
        }

        // 合并后的地震里，只要有一家机构的记录是新出现的，就算新地震。
        let fresh = merged.filter { quake in
            quake.allSolutions.contains { freshIDs.contains($0.id) }
        }
        notify(about: fresh)
        onRefreshed?()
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
            onAlert?(quake, level)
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

    /// 写给用户看的来源说明，例如“中国地震台网、USGS、EMSC”。
    var sourceSummary: String {
        SourceSelection.summary(activeSources)
    }

    /// 状态栏文字，例：“4 个来源 · 19:32 更新”
    var statusLine: String {
        guard !activeSources.isEmpty, let lastUpdated else {
            return isLoading ? "正在加载…" : "尚未加载数据"
        }
        let name = activeSources.count == 1 ? (activeSources.first?.fullName ?? "") : "\(activeSources.count) 个来源"
        return "\(name) · \(Fmt.clock.string(from: lastUpdated)) 更新"
    }
}
