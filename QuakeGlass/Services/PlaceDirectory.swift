import Foundation
import CoreLocation

/// 内置地名库里的一条地名。
struct Place: Identifiable, Hashable, Sendable {
    enum Kind: Int, Sendable {
        case province = 0   // 省、自治区、直辖市、特别行政区
        case city = 1       // 地级市、自治州等
        case county = 2     // 县、区、县级市等
        case town = 3       // 乡、镇、街道
        case overseas = 9   // 海外城市
    }

    let id: String
    let kind: Kind
    /// 本级名称，如“杂多县”“萨呼腾镇”“首尔”。
    let name: String
    /// 完整路径，如“青海省 玉树藏族自治州 杂多县 萨呼腾镇”“韩国 首尔”。
    let path: String
    /// 本级中心点坐标（WGS-84）。乡镇街道和台湾省的区、乡镇没有自己的坐标。
    let latitude: Double?
    let longitude: Double?
    /// 自己没有坐标时，可用的上级行政区中心点。
    let fallbackLatitude: Double?
    let fallbackLongitude: Double?
    /// 提供后备坐标的上级名称。
    let fallbackName: String?
    /// 用于搜索的小写字符串（海外地点还包含英文名）。
    let searchKey: String

    var hasOwnCoordinate: Bool { latitude != nil && longitude != nil }

    var ownCoordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var fallbackCoordinate: CLLocationCoordinate2D? {
        guard let fallbackLatitude, let fallbackLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: fallbackLatitude, longitude: fallbackLongitude)
    }

    /// 类别的中文说明。
    var kindLabel: String {
        switch kind {
        case .province: return "省级"
        case .city: return "市级"
        case .county: return "县级"
        case .town: return "乡镇街道"
        case .overseas: return "海外"
        }
    }
}

/// 离某个坐标最近的参考地点。
struct PlaceHint: Sendable {
    let path: String
    let distanceKm: Double
    /// 从参考地点看向目标的八方位：北、东北、东……
    let direction: String

    /// 例：“青海省 玉树藏族自治州 杂多县 西北方向约 60 公里”
    var text: String {
        if distanceKm < 5 {
            return "\(path) 中心附近"
        }
        let distance = Fmt.roundedDistance(distanceKm)
        // 正方位写成“以北”，斜方位写成“西南方向”。
        if direction.count == 1 {
            return "\(path) 以\(direction)\(distance)"
        }
        return "\(path) \(direction)方向\(distance)"
    }
}

/// 内置地名库：国内省、市、县、乡镇（街道）四级行政区划（含香港、澳门特别行政区和台湾省），
/// 以及海外的各国首都和重要城市。数据文件由 tools/build_places.py 生成。
actor PlaceDirectory {
    static let shared = PlaceDirectory()

    private var loaded = false
    /// 可以被搜索到的全部地名。
    private var places: [Place] = []
    /// 用来计算“参考位置”的地点：有坐标的县级行政区、台湾省各市县、海外城市。
    private var anchors: [Place] = []

    /// 国内参考地点的最大距离；超过就不给出参考位置。
    private static let domesticHintRadiusKm = 500.0
    /// 海外参考地点的最大距离。
    private static let overseasHintRadiusKm = 800.0

    /// 地名库里可搜索的地名总数。
    func placeCount() -> Int {
        loadIfNeeded()
        return places.count
    }

    /// 读取并解析数据文件；只在第一次调用时真正执行。
    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let china = PlaceDirectory.readResource("places_cn")
        let world = PlaceDirectory.readResource("places_world")
        let parsed = PlaceDirectory.parse(china: china, world: world)
        places = parsed.places
        anchors = parsed.anchors
    }

    private static func readResource(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "" }
        return text
    }

    // MARK: 解析

    private struct RawRecord {
        let id: String
        let parentID: String
        let level: Int
        let name: String
        let latitude: Double?
        let longitude: Double?
    }

    /// 解析两份数据文件的文本。写成静态函数，自检时可以直接用样例文本调用。
    static func parse(china: String, world: String) -> (places: [Place], anchors: [Place]) {
        var records: [String: RawRecord] = [:]
        var order: [String] = []

        for line in china.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 6, let level = Int(fields[2]) else { continue }
            let id = String(fields[0])
            let record = RawRecord(
                id: id,
                parentID: String(fields[1]),
                level: level,
                name: String(fields[3]),
                latitude: Double(fields[4]),
                longitude: Double(fields[5])
            )
            records[id] = record
            order.append(id)
        }

        var places: [Place] = []
        var anchors: [Place] = []
        places.reserveCapacity(order.count + 400)

        for id in order {
            guard let record = records[id] else { continue }

            // 自下而上收集各级名称，以及最近一个有坐标的上级。
            var names: [String] = [record.name]
            var fallback: RawRecord?
            var parentID = record.parentID
            var parentName: String?
            var depth = 0
            while !parentID.isEmpty, let parent = records[parentID], depth < 6 {
                if parentName == nil { parentName = parent.name }
                // 直辖市等情况下上下两级同名（如“北京市/北京市”），路径里只保留一个。
                if names.last != parent.name {
                    names.append(parent.name)
                }
                if fallback == nil, record.latitude == nil, parent.latitude != nil {
                    fallback = parent
                }
                parentID = parent.parentID
                depth += 1
            }
            let path = names.reversed().joined(separator: " ")

            let kind = Place.Kind(rawValue: record.level) ?? .town
            let place = Place(
                id: record.id,
                kind: kind,
                name: record.name,
                path: path,
                latitude: record.latitude,
                longitude: record.longitude,
                fallbackLatitude: fallback?.latitude,
                fallbackLongitude: fallback?.longitude,
                fallbackName: fallback?.name,
                searchKey: path.lowercased()
            )

            // 与上级同名的条目只是数据里补齐层级用的，不单独列为搜索结果。
            let isFiller = (parentName == record.name)
            if !isFiller {
                places.append(place)
            }

            // 参考位置的候选：有坐标的县级条目（含补齐条目，例如东莞市、香港特别行政区），
            // 以及台湾省各市县（它们下面的区、乡镇没有坐标）。
            if place.hasOwnCoordinate {
                if kind == .county || (kind == .city && record.id.hasPrefix("71")) {
                    anchors.append(place)
                }
            }
        }

        var index = 0
        for line in world.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 5,
                  let latitude = Double(fields[3]),
                  let longitude = Double(fields[4])
            else { continue }
            let country = String(fields[0])
            let city = String(fields[1])
            let english = String(fields[2])
            // 新加坡、摩纳哥这类国名和城市名相同的，只写一次。
            let path = (country == city) ? city : "\(country) \(city)"
            let place = Place(
                id: "world-\(index)",
                kind: .overseas,
                name: city,
                path: path,
                latitude: latitude,
                longitude: longitude,
                fallbackLatitude: nil,
                fallbackLongitude: nil,
                fallbackName: nil,
                searchKey: "\(path) \(english)".lowercased()
            )
            index += 1
            places.append(place)
            anchors.append(place)
        }

        return (places, anchors)
    }

    // MARK: 搜索

    /// 按关键字搜索地名。多个关键字用空格分开，必须全部出现在完整路径里，例如“玉树 杂多”。
    func search(_ query: String, limit: Int = 80) -> [Place] {
        loadIfNeeded()
        return PlaceDirectory.search(query, in: places, limit: limit)
    }

    static func search(_ query: String, in places: [Place], limit: Int) -> [Place] {
        let tokens = query
            .lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "　" || $0 == "," || $0 == "，" })
            .map(String.init)
        guard !tokens.isEmpty else { return [] }
        let last = tokens[tokens.count - 1]
        let whole = tokens.joined()

        var scored: [(score: Int, place: Place)] = []
        for place in places {
            var matchesAll = true
            for token in tokens where !place.searchKey.contains(token) {
                matchesAll = false
                break
            }
            guard matchesAll else { continue }

            let name = place.name.lowercased()
            let rank: Int
            if name == whole || name == last {
                rank = 0
            } else if name.hasPrefix(last) {
                rank = 1
            } else if name.contains(last) {
                rank = 2
            } else {
                rank = 3
            }
            // 名称匹配程度优先，其次层级高的在前，再其次路径短的在前。
            let kindWeight = place.kind == .overseas ? 2 : place.kind.rawValue
            scored.append((rank * 1000 + kindWeight * 100 + min(99, place.path.count), place))
        }

        scored.sort { $0.score < $1.score }
        return scored.prefix(limit).map { $0.place }
    }

    // MARK: 参考位置

    /// 离给定坐标最近的参考地点；太远时返回 nil。
    func hint(latitude: Double, longitude: Double) -> PlaceHint? {
        loadIfNeeded()
        return PlaceDirectory.hint(latitude: latitude, longitude: longitude, anchors: anchors)
    }

    static func hint(latitude: Double, longitude: Double, anchors: [Place]) -> PlaceHint? {
        let target = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let cosLatitude = cos(latitude * .pi / 180)

        // 先用平面近似粗选最近的几个，再用精确距离比较。
        var candidates: [(approx: Double, place: Place)] = []
        for place in anchors {
            guard let lat = place.latitude, let lon = place.longitude else { continue }
            var dLon = lon - longitude
            if dLon > 180 { dLon -= 360 }
            if dLon < -180 { dLon += 360 }
            let dx = dLon * cosLatitude
            let dy = lat - latitude
            candidates.append((dx * dx + dy * dy, place))
        }
        guard !candidates.isEmpty else { return nil }
        candidates.sort { $0.approx < $1.approx }

        var best: (place: Place, distanceKm: Double)?
        for candidate in candidates.prefix(8) {
            guard let coordinate = candidate.place.ownCoordinate else { continue }
            let d = Geo.distanceKm(from: coordinate, to: target)
            if best == nil || d < best!.distanceKm {
                best = (candidate.place, d)
            }
        }
        guard let found = best, let origin = found.place.ownCoordinate else { return nil }

        let radius = found.place.kind == .overseas ? overseasHintRadiusKm : domesticHintRadiusKm
        guard found.distanceKm <= radius else { return nil }

        let bearing = Geo.bearingDegrees(from: origin, to: target)
        return PlaceHint(path: found.place.path, distanceKm: found.distanceKm, direction: Geo.compass8(bearing))
    }
}
