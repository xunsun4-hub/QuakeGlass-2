import Foundation
import CoreLocation

/// 数据来源机构。
enum QuakeSource: String, CaseIterable, Identifiable, Sendable {
    case cenc
    case usgs

    var id: String { rawValue }

    /// 完整名称，用于“数据来源”标注。
    var fullName: String {
        switch self {
        case .cenc: return "中国地震台网速报目录"
        case .usgs: return "美国地质调查局（USGS）"
        }
    }

    /// 简称，用于列表、状态栏等空间有限的位置。
    var shortName: String {
        switch self {
        case .cenc: return "中国地震台网"
        case .usgs: return "USGS"
        }
    }

    /// 机构的公开网站。
    var homepage: URL {
        switch self {
        case .cenc: return URL(string: "https://data.earthquake.cn/datashare/report.shtml?PAGEID=earthquake_subao")!
        case .usgs: return URL(string: "https://earthquake.usgs.gov/earthquakes/map/")!
        }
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

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
