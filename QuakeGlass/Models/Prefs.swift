import Foundation
import CoreLocation

/// UserDefaults 键名。界面用 @AppStorage 读写，后台逻辑用 UserDefaults 直接读取，两边共用这些键。
enum PrefKey {
    /// 启用的数据来源，用逗号分隔的来源代号，例如 "cenc,usgs,emsc,gfz"。
    static let enabledSources = "enabledSources"
    static let timeRange = "timeRange"
    static let listMode = "listMode"
    static let minMagnitudeShown = "minMagnitudeShown"
    static let mapStyle = "mapStyle"
    static let refreshSeconds = "refreshSeconds"
    static let showMenuBarExtra = "showMenuBarExtra"

    // 普通通知
    static let notifyEnabled = "notifyEnabled"
    static let notifyMinMagnitude = "notifyMinMagnitude"
    static let nearbyEnabled = "nearbyEnabled"
    static let nearbyRadiusKm = "nearbyRadiusKm"
    static let nearbyMinMagnitude = "nearbyMinMagnitude"

    // 重要警告
    static let majorEnabled = "majorEnabled"
    static let majorMinMagnitude = "majorMinMagnitude"
    static let majorNearbyMinMagnitude = "majorNearbyMinMagnitude"
    static let alarmSoundEnabled = "alarmSoundEnabled"

    // 我的位置
    static let homeName = "homeName"
    static let homeLatitude = "homeLatitude"
    static let homeLongitude = "homeLongitude"

    // 智能分析
    static let aiBaseURL = "aiBaseURL"
    static let aiModel = "aiModel"
    static let aiIncludeDistance = "aiIncludeDistance"
    /// 主动服务：自动生成每日简报、自动解读触发提醒的新地震。
    static let aiProactive = "aiProactive"
    /// 接口不在本机时，是否也允许主动调用（会自动把列表数据发给该接口）。
    static let aiProactiveRemote = "aiProactiveRemote"
    /// 自动解读完成后是否再发一条通知。
    static let aiProactiveNotify = "aiProactiveNotify"
}

/// 默认值集中放在这里，保证 @AppStorage 的默认值和后台读取到的默认值一致。
enum PrefDefault {
    static let enabledSources = "cenc,usgs,emsc,gfz"
    static let timeRange = TimeRange.today
    static let listMode = ListMode.time
    static let minMagnitudeShown = 0.0
    static let mapStyle = MapStyleChoice.threeD
    static let refreshSeconds = 60.0
    static let showMenuBarExtra = true

    static let notifyEnabled = true
    static let notifyMinMagnitude = 5.0
    static let nearbyEnabled = true
    static let nearbyRadiusKm = 300.0
    static let nearbyMinMagnitude = 3.0

    static let majorEnabled = true
    static let majorMinMagnitude = 6.0
    static let majorNearbyMinMagnitude = 4.5
    static let alarmSoundEnabled = true

    static let homeName = ""

    /// 本机 Ollama 的 OpenAI 兼容接口地址。
    static let aiBaseURL = "http://localhost:11434/v1"
    static let aiModel = ""
    static let aiIncludeDistance = false
    static let aiProactive = true
    static let aiProactiveRemote = false
    static let aiProactiveNotify = true

    /// 在启动时调用一次。
    static func register(in defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            PrefKey.enabledSources: enabledSources,
            PrefKey.timeRange: timeRange.rawValue,
            PrefKey.listMode: listMode.rawValue,
            PrefKey.minMagnitudeShown: minMagnitudeShown,
            PrefKey.mapStyle: mapStyle.rawValue,
            PrefKey.refreshSeconds: refreshSeconds,
            PrefKey.showMenuBarExtra: showMenuBarExtra,
            PrefKey.notifyEnabled: notifyEnabled,
            PrefKey.notifyMinMagnitude: notifyMinMagnitude,
            PrefKey.nearbyEnabled: nearbyEnabled,
            PrefKey.nearbyRadiusKm: nearbyRadiusKm,
            PrefKey.nearbyMinMagnitude: nearbyMinMagnitude,
            PrefKey.majorEnabled: majorEnabled,
            PrefKey.majorMinMagnitude: majorMinMagnitude,
            PrefKey.majorNearbyMinMagnitude: majorNearbyMinMagnitude,
            PrefKey.alarmSoundEnabled: alarmSoundEnabled,
            PrefKey.homeName: homeName,
            PrefKey.homeLatitude: 0.0,
            PrefKey.homeLongitude: 0.0,
            PrefKey.aiBaseURL: aiBaseURL,
            PrefKey.aiModel: aiModel,
            PrefKey.aiIncludeDistance: aiIncludeDistance,
            PrefKey.aiProactive: aiProactive,
            PrefKey.aiProactiveRemote: aiProactiveRemote,
            PrefKey.aiProactiveNotify: aiProactiveNotify,
        ])
    }
}

/// 启用了哪些数据来源。保存为逗号分隔的来源代号。
enum SourceSelection {
    /// 把保存的文字解析成来源列表，按固定的优先顺序排列；一个都认不出时返回空列表。
    static func parse(_ raw: String) -> [QuakeSource] {
        let names = Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        return QuakeSource.allCases.filter { names.contains($0.rawValue) }
    }

    static func format(_ sources: [QuakeSource]) -> String {
        QuakeSource.allCases.filter { sources.contains($0) }.map(\.rawValue).joined(separator: ",")
    }

    static func current(from defaults: UserDefaults = .standard) -> [QuakeSource] {
        parse(defaults.string(forKey: PrefKey.enabledSources) ?? PrefDefault.enabledSources)
    }

    /// 写给用户看的来源说明，例如“中国地震台网、USGS、EMSC”。
    static func summary(_ sources: [QuakeSource]) -> String {
        sources.isEmpty ? "—" : sources.map(\.shortName).joined(separator: "、")
    }
}

/// 显示的时间范围。
enum TimeRange: String, CaseIterable, Identifiable, Sendable {
    case today
    case day
    case week
    case month

    var id: String { rawValue }

    var label: String {
        switch self {
        case .today: return "今日"
        case .day: return "24 小时"
        case .week: return "7 天"
        case .month: return "30 天"
        }
    }

    /// 这个范围最早的时刻。“今日”从北京时间当天 0 点算起。
    func cutoff(now: Date = Date()) -> Date {
        switch self {
        case .today: return Fmt.beijingCalendar.startOfDay(for: now)
        case .day: return now.addingTimeInterval(-86_400)
        case .week: return now.addingTimeInterval(-7 * 86_400)
        case .month: return now.addingTimeInterval(-30 * 86_400)
        }
    }

    /// 范围的时间跨度（秒），统计图用它决定按小时还是按天分组。
    func span(now: Date = Date()) -> TimeInterval {
        now.timeIntervalSince(cutoff(now: now))
    }

    /// USGS 汇总数据（GeoJSON Summary Feed）中对应的文件名。
    var usgsFeedName: String {
        switch self {
        case .today, .day: return "4.5_day"
        case .week: return "4.5_week"
        case .month: return "4.5_month"
        }
    }
}

/// 列表的排列方式。
enum ListMode: String, CaseIterable, Identifiable, Sendable {
    case time
    case magnitude
    case region

    var id: String { rawValue }

    var label: String {
        switch self {
        case .time: return "按时间"
        case .magnitude: return "按震级"
        case .region: return "按地区"
        }
    }
}

/// 地图样式。
enum MapStyleChoice: String, CaseIterable, Identifiable, Sendable {
    case threeD
    case classic
    case satellite

    var id: String { rawValue }

    var label: String {
        switch self {
        case .threeD: return "3D"
        case .classic: return "经典"
        case .satellite: return "卫星"
        }
    }
}

/// “我的位置”：用户在设置里选的地点或手动填写的坐标，用来计算震中距。
/// 不使用系统定位，因此不需要定位权限；位置只保存在本机。
struct HomeLocation: Equatable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 根据设置项解析出位置；未设置或数值不合法时返回 nil。
    static func resolve(name: String, latitude: Double, longitude: Double) -> HomeLocation? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else { return nil }
        return HomeLocation(name: trimmed, latitude: latitude, longitude: longitude)
    }

    static func current(from defaults: UserDefaults = .standard) -> HomeLocation? {
        resolve(
            name: defaults.string(forKey: PrefKey.homeName) ?? "",
            latitude: defaults.double(forKey: PrefKey.homeLatitude),
            longitude: defaults.double(forKey: PrefKey.homeLongitude)
        )
    }
}

/// 提醒的级别。
enum AlertLevel: Int, Comparable, Sendable {
    case none = 0
    /// 普通通知。
    case normal = 1
    /// 重要警告：更醒目的通知、提示音、程序坞图标跳动、窗口内警告条。
    case major = 2

    static func < (lhs: AlertLevel, rhs: AlertLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 通知规则（纯逻辑，便于自检）。
struct NotifyRules: Sendable {
    var enabled: Bool
    /// 不论远近，震级达到该值就通知。
    var globalMinMagnitude: Double
    var nearbyEnabled: Bool
    var nearbyRadiusKm: Double
    /// 震中距在 nearbyRadiusKm 以内时，震级达到该值就通知。
    var nearbyMinMagnitude: Double

    var majorEnabled: Bool
    /// 不论远近，震级达到该值就作为重要警告。
    var majorMinMagnitude: Double
    /// 震中距在 nearbyRadiusKm 以内时，震级达到该值就作为重要警告。
    var majorNearbyMinMagnitude: Double

    var home: HomeLocation?

    static func current(from defaults: UserDefaults = .standard) -> NotifyRules {
        NotifyRules(
            enabled: defaults.bool(forKey: PrefKey.notifyEnabled),
            globalMinMagnitude: defaults.double(forKey: PrefKey.notifyMinMagnitude),
            nearbyEnabled: defaults.bool(forKey: PrefKey.nearbyEnabled),
            nearbyRadiusKm: defaults.double(forKey: PrefKey.nearbyRadiusKm),
            nearbyMinMagnitude: defaults.double(forKey: PrefKey.nearbyMinMagnitude),
            majorEnabled: defaults.bool(forKey: PrefKey.majorEnabled),
            majorMinMagnitude: defaults.double(forKey: PrefKey.majorMinMagnitude),
            majorNearbyMinMagnitude: defaults.double(forKey: PrefKey.majorNearbyMinMagnitude),
            home: HomeLocation.current(from: defaults)
        )
    }

    /// 震中到“我的位置”的距离（千米）；未设置位置时为 nil。
    func distanceKm(to quake: Earthquake) -> Double? {
        guard let home else { return nil }
        return Geo.distanceKm(from: home.coordinate, to: quake.coordinate)
    }

    /// 是否在“我的位置”附近。
    private func isNearby(_ quake: Earthquake) -> Bool {
        guard nearbyEnabled, let distance = distanceKm(to: quake) else { return false }
        return distance <= nearbyRadiusKm
    }

    /// 这次地震应当使用的提醒级别。
    func level(for quake: Earthquake) -> AlertLevel {
        let nearby = isNearby(quake)

        if majorEnabled {
            if quake.magnitude >= majorMinMagnitude { return .major }
            if nearby && quake.magnitude >= majorNearbyMinMagnitude { return .major }
        }
        if enabled {
            if quake.magnitude >= globalMinMagnitude { return .normal }
            if nearby && quake.magnitude >= nearbyMinMagnitude { return .normal }
        }
        return .none
    }
}
