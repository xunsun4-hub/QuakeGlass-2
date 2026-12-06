import Foundation

/// 数据源返回的错误。
enum ProviderError: LocalizedError {
    case http(Int)
    case badFormat(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .http(let code): return "服务器返回 HTTP \(code)"
        case .badFormat(let detail): return "数据格式无法识别（\(detail)）"
        case .empty: return "返回的数据里没有可用的地震记录"
        }
    }
}

/// 一个地震数据源。要增加新的数据源，实现这个协议并在 QuakeStore 里登记即可。
protocol EarthquakeProvider: Sendable {
    var source: QuakeSource { get }
    func fetch(range: TimeRange) async throws -> [Earthquake]
}

/// 网络请求。只使用 HTTPS（遵循系统的 App Transport Security 默认策略）。
enum Network {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [
            "User-Agent": "QuakeGlass/1.0 (macOS)",
            "Accept": "application/json, text/plain, */*",
        ]
        return URLSession(configuration: configuration)
    }()

    static func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ProviderError.http(http.statusCode)
        }
        return data
    }

    /// 把错误转成简短的中文说明。
    static func describe(_ error: Error) -> String {
        if let providerError = error as? ProviderError {
            return providerError.errorDescription ?? "未知错误"
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "没有网络连接"
            case .timedOut:
                return "连接超时"
            case .cannotFindHost, .dnsLookupFailed:
                return "找不到服务器"
            case .cannotConnectToHost, .networkConnectionLost:
                return "无法连接服务器"
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "安全连接（HTTPS）失败"
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}

// MARK: - USGS

/// 美国地质调查局（USGS）的 GeoJSON 汇总数据。
/// 官方说明：https://earthquake.usgs.gov/earthquakes/feed/v1.0/geojson.php （数据每分钟更新一次）
struct USGSProvider: EarthquakeProvider {
    let source = QuakeSource.usgs

    func fetch(range: TimeRange) async throws -> [Earthquake] {
        let address = "https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/\(range.usgsFeedName).geojson"
        guard let url = URL(string: address) else {
            throw ProviderError.badFormat("地址无效")
        }
        let data = try await Network.get(url)
        return try USGSProvider.parse(data)
    }

    private struct Feed: Decodable {
        struct Feature: Decodable {
            struct Properties: Decodable {
                let mag: Double?
                let place: String?
                /// 发震时刻：自 1970-01-01 00:00:00 UTC 起的毫秒数。
                let time: Double?
                let url: String?
                let status: String?
                let tsunami: Int?
                let magType: String?
                let type: String?
            }

            struct Geometry: Decodable {
                /// [经度, 纬度, 深度(千米)]
                let coordinates: [Double?]
            }

            let id: String?
            let properties: Properties
            let geometry: Geometry?
        }

        let features: [Feature]
    }

    static func parse(_ data: Data) throws -> [Earthquake] {
        let feed: Feed
        do {
            feed = try JSONDecoder().decode(Feed.self, from: data)
        } catch {
            throw ProviderError.badFormat("USGS GeoJSON")
        }

        var result: [Earthquake] = []
        result.reserveCapacity(feed.features.count)

        for feature in feed.features {
            let properties = feature.properties
            // 该数据里还可能有爆破、矿震等非地震事件，这里只保留地震。
            if let type = properties.type, type != "earthquake" { continue }

            guard let nativeID = feature.id,
                  let magnitude = properties.mag,
                  let milliseconds = properties.time,
                  let coordinates = feature.geometry?.coordinates,
                  coordinates.count >= 2,
                  let longitude = coordinates[0],
                  let latitude = coordinates[1],
                  (-90.0...90.0).contains(latitude),
                  (-180.0...180.0).contains(longitude)
            else { continue }

            let depth: Double? = coordinates.count >= 3 ? coordinates[2] : nil
            let original = (properties.place ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let place = original.isEmpty ? "未知地点" : localizedPlace(original)

            let status: ReviewStatus
            switch properties.status ?? "" {
            case "reviewed": status = .reviewed
            case "automatic": status = .automatic
            default: status = .unknown
            }

            result.append(
                Earthquake(
                    id: "usgs:\(nativeID)",
                    source: .usgs,
                    time: Date(timeIntervalSince1970: milliseconds / 1000.0),
                    latitude: latitude,
                    longitude: longitude,
                    depthKm: depth,
                    magnitude: magnitude,
                    magnitudeType: properties.magType,
                    place: place,
                    originalPlace: (original.isEmpty || original == place) ? nil : original,
                    status: status,
                    detailURL: properties.url.flatMap { URL(string: $0) },
                    tsunamiFlag: (properties.tsunami ?? 0) == 1
                )
            )
        }

        return result.sorted { $0.time > $1.time }
    }

    /// 十六方位的中文名称。
    private static let compass16: [String: String] = [
        "N": "北", "NNE": "北东北", "NE": "东北", "ENE": "东东北",
        "E": "东", "ESE": "东东南", "SE": "东南", "SSE": "南东南",
        "S": "南", "SSW": "南西南", "SW": "西南", "WSW": "西西南",
        "W": "西", "WNW": "西西北", "NW": "西北", "NNW": "北西北",
    ]

    /// 把 USGS 的英文地点描述改写成中文语序，地名本身保留原文。
    /// 例："76 km SSW of Kokopo, Papua New Guinea" → "Kokopo, Papua New Guinea 南西南方向 76 公里"
    /// 不符合这种句式的描述原样返回。
    static func localizedPlace(_ place: String) -> String {
        let pattern = "^(\\d+(?:\\.\\d+)?)\\s*km\\s+([NSEW]{1,3})\\s+of\\s+(.+)$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return place }
        let fullRange = NSRange(place.startIndex..<place.endIndex, in: place)
        guard let match = regex.firstMatch(in: place, options: [], range: fullRange),
              match.numberOfRanges == 4,
              let distanceRange = Range(match.range(at: 1), in: place),
              let directionRange = Range(match.range(at: 2), in: place),
              let nameRange = Range(match.range(at: 3), in: place),
              let direction = compass16[String(place[directionRange])]
        else { return place }

        let distance = String(place[distanceRange])
        let name = String(place[nameRange])
        if direction.count == 1 {
            return "\(name) 以\(direction) \(distance) 公里"
        }
        return "\(name) \(direction)方向 \(distance) 公里"
    }
}

// MARK: - 中国地震台网中心

/// 中国地震台网中心（CENC）速报数据，取自其官方网站所用的数据接口。
///
/// 注意：这两个地址是官方网站内部使用的接口，没有公开的接口文档，
/// 返回格式是按长期以来的实际格式编写的，解析时对字段类型做了宽容处理。
/// 若官方调整了接口，这里会解析失败，应用会按设置自动改用其他数据源并在界面上说明。
struct CENCProvider: EarthquakeProvider {
    let source = QuakeSource.cenc

    static let endpoints = [
        "https://news.ceic.ac.cn/ajax/google",
        "https://www.ceic.ac.cn/ajax/speedsearch?num=6&&page=1",
    ]

    func fetch(range: TimeRange) async throws -> [Earthquake] {
        var lastError: Error = ProviderError.empty
        for address in CENCProvider.endpoints {
            guard let url = URL(string: address) else { continue }
            do {
                let data = try await Network.get(url)
                let list = try CENCProvider.parse(data)
                if !list.isEmpty { return list }
                lastError = ProviderError.empty
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// 发震时刻的格式。台网发布的时刻是北京时间（UTC+8）。
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let text = value as? String {
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    /// 解析两种已知格式：
    /// 1. 直接是记录数组：[ {…}, {…} ]
    /// 2. 带括号外壳、记录放在 "shuju" 字段里：( { "shuju": [ {…} ], … } )
    static func parse(_ data: Data) throws -> [Earthquake] {
        guard var text = String(data: data, encoding: .utf8) else {
            throw ProviderError.badFormat("编码不是 UTF-8")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if text.hasSuffix(";") { text.removeLast() }

        // 去掉可能存在的括号外壳，如 "( … )" 或 "callback( … )"。
        if text.hasSuffix(")"),
           let open = text.firstIndex(of: "("),
           let firstBracket = text.firstIndex(where: { $0 == "{" || $0 == "[" }),
           open < firstBracket {
            text = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
        }

        guard let jsonData = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: jsonData, options: [])
        else {
            throw ProviderError.badFormat("不是合法的 JSON")
        }

        let records: [[String: Any]]
        if let array = object as? [[String: Any]] {
            records = array
        } else if let dictionary = object as? [String: Any], let array = dictionary["shuju"] as? [[String: Any]] {
            records = array
        } else {
            throw ProviderError.badFormat("缺少地震记录列表")
        }

        var result: [Earthquake] = []
        var seen = Set<String>()
        result.reserveCapacity(records.count)

        for record in records {
            guard let timeText = string(record["O_TIME"]),
                  let time = timeFormatter.date(from: String(timeText.prefix(19))),
                  let latitude = number(record["EPI_LAT"]),
                  let longitude = number(record["EPI_LON"]),
                  let magnitude = number(record["M"]),
                  (-90.0...90.0).contains(latitude),
                  (-180.0...180.0).contains(longitude)
            else { continue }

            let nativeID = string(record["NEW_DID"])
                ?? string(record["CATA_ID"])
                ?? string(record["id"])
                ?? "\(timeText)|\(latitude)|\(longitude)"
            let id = "cenc:\(nativeID)"
            if seen.contains(id) { continue }
            seen.insert(id)

            let flag = (string(record["AUTO_FLAG"]) ?? "").uppercased()
            let status: ReviewStatus
            if flag == "M" {
                status = .reviewed
            } else if flag.hasPrefix("A") {
                status = .automatic
            } else {
                status = .unknown
            }

            result.append(
                Earthquake(
                    id: id,
                    source: .cenc,
                    time: time,
                    latitude: latitude,
                    longitude: longitude,
                    depthKm: number(record["EPI_DEPTH"]),
                    magnitude: magnitude,
                    magnitudeType: nil,
                    place: string(record["LOCATION_C"]) ?? "未知地点",
                    originalPlace: nil,
                    status: status,
                    detailURL: QuakeSource.cenc.homepage,
                    tsunamiFlag: false
                )
            )
        }

        return result.sorted { $0.time > $1.time }
    }
}
