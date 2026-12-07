import Foundation
import CoreLocation

/// 数据来源机构。排列顺序同时也是“同一次地震由谁的参数作为主记录”的优先顺序。
enum QuakeSource: String, CaseIterable, Identifiable, Sendable {
    case cenc
    case usgs
    case emsc
    case gfz
    case ga
    case bmkg
    case geonet
    case ingv
    case nrcan
    case hko

    var id: String { rawValue }

    /// 完整名称，用于“数据来源”标注。
    var fullName: String {
        switch self {
        case .cenc: return "中国地震台网速报目录"
        case .usgs: return "美国地质调查局（USGS）"
        case .emsc: return "欧洲-地中海地震中心（EMSC）"
        case .gfz: return "德国地学研究中心 GEOFON（GFZ）"
        case .ga: return "澳大利亚地球科学局（GA）"
        case .bmkg: return "印度尼西亚气象气候和地球物理局（BMKG）"
        case .geonet: return "新西兰 GeoNet"
        case .ingv: return "意大利国家地球物理与火山学研究所（INGV）"
        case .nrcan: return "加拿大自然资源部（NRCan）"
        case .hko: return "香港天文台"
        }
    }

    /// 简称，用于列表、状态栏等空间有限的位置。
    var shortName: String {
        switch self {
        case .cenc: return "中国地震台网"
        case .usgs: return "USGS"
        case .emsc: return "EMSC"
        case .gfz: return "GFZ"
        case .ga: return "GA"
        case .bmkg: return "BMKG"
        case .geonet: return "GeoNet"
        case .ingv: return "INGV"
        case .nrcan: return "NRCan"
        case .hko: return "香港天文台"
        }
    }

    /// 机构的公开网站。
    var homepage: URL {
        switch self {
        case .cenc: return URL(string: "https://data.earthquake.cn/datashare/report.shtml?PAGEID=earthquake_subao")!
        case .usgs: return URL(string: "https://earthquake.usgs.gov/earthquakes/map/")!
        case .emsc: return URL(string: "https://www.seismicportal.eu/")!
        case .gfz: return URL(string: "https://geofon.gfz.de/eqinfo/list.php")!
        case .ga: return URL(string: "https://earthquakes.ga.gov.au/")!
        case .bmkg: return URL(string: "https://www.bmkg.go.id/")!
        case .geonet: return URL(string: "https://www.geonet.org.nz/earthquake")!
        case .ingv: return URL(string: "https://terremoti.ingv.it/")!
        case .nrcan: return URL(string: "https://www.earthquakescanada.nrcan.gc.ca/")!
        case .hko: return URL(string: "https://www.hko.gov.hk/sc/gts/equake/quake-info.htm")!
        }
    }

    /// 这个来源在本应用里能提供什么（写给用户看的说明）。
    var coverage: String {
        switch self {
        case .cenc: return "国内 3.0 级、全球 5.5 级的地震（按其页面说明）。中文地名。页面注明“不定期更新”。"
        case .usgs: return "全球 4.5 级及以上。汇总数据每分钟更新。"
        case .emsc: return "全球，本应用取 4.5 级及以上。"
        case .gfz: return "全球，本应用取 4.5 级及以上。"
        case .ga: return "最近 7 天：澳大利亚及全球较大地震，本应用取 3.5 级及以上。"
        case .bmkg: return "印度尼西亚及周边最近 15 次 5.0 级及以上地震（按其数据页面说明）。"
        case .geonet: return "新西兰及周边，本应用取 4.0 级及以上。"
        case .ingv: return "意大利及周边，以及全球较大地震，本应用取 3.5 级及以上。"
        case .nrcan: return "加拿大及周边，本应用取 3.5 级及以上。"
        case .hko: return "只提供最近一条全球强震速报。中文地名，不含震源深度。"
        }
    }

    /// 是否覆盖全球（用于设置界面分组）。
    var isGlobal: Bool {
        switch self {
        case .cenc, .usgs, .emsc, .gfz, .hko: return true
        case .ga, .bmkg, .geonet, .ingv, .nrcan: return false
        }
    }

    /// 向这个来源取数据的最短间隔（秒）。更新不频繁或只覆盖局部地区的来源不需要每分钟都取。
    var minimumInterval: TimeInterval {
        switch self {
        case .cenc, .usgs, .emsc, .gfz: return 55
        case .ga, .bmkg, .geonet, .ingv, .nrcan, .hko: return 175
        }
    }

    /// 排在前面的来源优先作为主记录。
    var priority: Int {
        QuakeSource.allCases.firstIndex(of: self) ?? Int.max
    }
}

/// 测定类型：正式测定（人工复核）或自动测定。
enum ReviewStatus: String, Sendable {
    case reviewed
    case automatic
    case unknown

    /// 中文标签；来源未说明时返回 nil，界面上不显示。
    var label: String? {
        switch self {
        case .reviewed: return "正式测定"
        case .automatic: return "自动测定"
        case .unknown: return nil
        }
    }
}

/// 一次地震事件（各数据源统一后的结构）。
struct Earthquake: Identifiable, Hashable, Sendable {
    /// 全局唯一标识，格式为“来源:来源内编号”。
    let id: String
    let source: QuakeSource
    /// 发震时刻。
    let time: Date
    /// 震中纬度（北纬为正）。
    let latitude: Double
    /// 震中经度（东经为正）。
    let longitude: Double
    /// 震源深度（千米）；来源未提供时为 nil。
    let depthKm: Double?
    /// 震级。
    let magnitude: Double
    /// 震级类型（如 mb、mww），仅部分来源提供。
    let magnitudeType: String?
    /// 用于显示的地点描述。
    let place: String
    /// 来源给出的原始地点文字（与 place 不同时才有值）。
    let originalPlace: String?
    let status: ReviewStatus
    /// 该事件在来源网站上的页面。
    let detailURL: URL?
    /// 来源是否为该事件标记了海啸相关信息（仅 USGS 提供此字段）。
    let tsunamiFlag: Bool
    /// 来源给出的事件类型（如“天然地震”），仅部分来源提供。
    var eventType: String? = nil

    /// 来源标明这不是天然地震时，返回它的类型文字（如“爆破”“塌陷”）；否则为 nil。
    var nonNaturalType: String? {
        guard let eventType, !eventType.isEmpty, eventType != "天然地震" else { return nil }
        return eventType
    }

    /// 其他机构对同一次地震的测定结果（启用多个来源并合并后才有）。
    var alternates: [Earthquake] = []

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 本条记录加上其他机构的记录，主记录在最前。
    var allSolutions: [Earthquake] {
        var primary = self
        primary.alternates = []
        return [primary] + alternates
    }

    /// 列表里用的来源标注，例如“USGS”或“中国地震台网 +2”。
    var sourceTag: String {
        alternates.isEmpty ? source.shortName : "\(source.shortName) +\(alternates.count)"
    }

    /// 各机构给出的震级范围；只有一家机构或各家相同时为 nil。
    var magnitudeSpread: ClosedRange<Double>? {
        let values = allSolutions.map(\.magnitude)
        guard let low = values.min(), let high = values.max(), high - low >= 0.05 else { return nil }
        return low...high
    }
}
