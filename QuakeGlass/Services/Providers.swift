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
/// 一次取数据的结果。
struct FetchResult: Sendable {
    /// 按时间从新到旧排列的地震记录。
    var quakes: [Earthquake]
    /// 需要让用户知道的情况（例如记录太多没有取全）；没有则为 nil。
    var note: String?
}

protocol EarthquakeProvider: Sendable {
    var source: QuakeSource { get }
    func fetch(range: TimeRange) async throws -> FetchResult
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
            "Accept": "application/json, text/html, text/plain, */*",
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

    func fetch(range: TimeRange) async throws -> FetchResult {
        let address = "https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/\(range.usgsFeedName).geojson"
        guard let url = URL(string: address) else {
            throw ProviderError.badFormat("地址无效")
        }
        let data = try await Network.get(url)
        return FetchResult(quakes: try USGSProvider.parse(data), note: nil)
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

// MARK: - 中国地震台网速报目录

/// 《中国地震台网速报目录》，由中国地震台网中心产出，在国家地震科学数据中心网站上发布。
/// 页面：https://data.earthquake.cn/datashare/report.shtml?PAGEID=earthquake_subao
///
/// 页面上的说明：收录国内 3.0 级和全球 5.5 级的地震记录，发震时刻为北京时间，“不定期更新”。
/// 也就是说它不是分秒必争的实时接口，新地震出现在目录里会比发震时刻晚一些。
///
/// 注意：这是一个给人看的网页，没有公开的数据接口说明，这里解析的是网页里的表格。
/// 网站改版后这里可能解析失败，应用会按设置自动改用其他数据源并在界面上说明。
struct CENCProvider: EarthquakeProvider {
    let source = QuakeSource.cenc

    static let pageAddress = "https://data.earthquake.cn/datashare/report.shtml"
    /// 一次请求最多取回的条数。
    static let pageSize = 500

    /// 解析一页的结果。
    struct Page {
        var quakes: [Earthquake]
        /// 按当前条件一共有多少页；大于 1 说明还有更早的记录没有取回。
        var pageCount: Int
    }

    /// 生成请求地址。起止日期按北京时间的日历日填写，前后各放宽一天；具体显示哪一段时间由界面筛选。
    static func requestURL(range: TimeRange, now: Date = Date()) -> URL? {
        let day: TimeInterval = 86_400
        let begin = range.cutoff(now: now).addingTimeInterval(-day)
        let end = now.addingTimeInterval(day)
        var components = URLComponents(string: pageAddress)
        components?.queryItems = [
            URLQueryItem(name: "PAGEID", value: "earthquake_subao"),
            URLQueryItem(name: "begtime", value: Fmt.dayKey.string(from: begin)),
            URLQueryItem(name: "endtime", value: Fmt.dayKey.string(from: end)),
            URLQueryItem(name: "minM", value: "0"),
            URLQueryItem(name: "catalog_PAGESIZE", value: String(pageSize)),
        ]
        return components?.url
    }

    func fetch(range: TimeRange) async throws -> FetchResult {
        guard let url = CENCProvider.requestURL(range: range) else {
            throw ProviderError.badFormat("地址无效")
        }
        let data = try await Network.get(url)
        let page = try CENCProvider.parse(data)
        var note: String?
        if page.pageCount > 1 {
            note = "这段时间的记录较多，只取回了最新的 \(page.quakes.count) 条"
        }
        return FetchResult(quakes: page.quakes, note: note)
    }

    /// 发震时刻的格式。目录里的时刻是北京时间（UTC+8）。
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.isLenient = false
        return formatter
    }()

    private static let rowPattern = try? NSRegularExpression(
        pattern: "<tr\\b.*?</tr>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let cellPattern = try? NSRegularExpression(
        pattern: "<t[dh]\\b([^>]*)>(.*?)</t[dh]>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let tagPattern = try? NSRegularExpression(pattern: "<[^>]+>", options: [])
    private static let pageCountPattern = try? NSRegularExpression(
        pattern: "共(?:&nbsp;|\\s)*<b>(\\d+)</b>(?:&nbsp;|\\s)*页", options: [])

    /// 去掉单元格里的标签和转义字符，得到纯文字。
    static func plainText(_ fragment: String) -> String {
        var text = fragment
        if let tagPattern {
            let whole = NSRange(text.startIndex..., in: text)
            text = tagPattern.stringByReplacingMatches(in: text, options: [], range: whole, withTemplate: "")
        }
        let entities = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&amp;": "&"]
        for (entity, replacement) in entities.sorted(by: { $0.key > $1.key }) where entity != "&amp;" {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 把表格拆成“行 → 可见单元格的文字”。隐藏的单元格（display:none）不算在内，这样表头和数据行的列才能对齐。
    static func tableRows(in table: String) -> [[String]] {
        guard let rowPattern, let cellPattern else { return [] }
        var result: [[String]] = []
        let whole = NSRange(table.startIndex..., in: table)
        for rowMatch in rowPattern.matches(in: table, options: [], range: whole) {
            guard let rowRange = Range(rowMatch.range, in: table) else { continue }
            let row = String(table[rowRange])
            var cells: [String] = []
            let rowWhole = NSRange(row.startIndex..., in: row)
            for cellMatch in cellPattern.matches(in: row, options: [], range: rowWhole) {
                guard let attributeRange = Range(cellMatch.range(at: 1), in: row),
                      let contentRange = Range(cellMatch.range(at: 2), in: row) else { continue }
                let attributes = row[attributeRange].lowercased().replacingOccurrences(of: " ", with: "")
                if attributes.contains("display:none") { continue }
                cells.append(plainText(String(row[contentRange])))
            }
            if !cells.isEmpty { result.append(cells) }
        }
        return result
    }

    /// 解析速报目录页面。
    /// 页面结构不是预期的样子时抛出错误；结构正确但这段时间没有记录时返回空列表。
    static func parse(_ data: Data) throws -> Page {
        guard let html = String(data: data, encoding: .utf8) else {
            throw ProviderError.badFormat("编码不是 UTF-8")
        }
        guard let marker = html.range(of: "id=\"earthquake_subao_guid_catalog_data\"")
                ?? html.range(of: "earthquake_subao_guid_catalog_data") else {
            throw ProviderError.badFormat("页面里没有找到速报目录表格")
        }
        let afterMarker = html[marker.upperBound...]
        let tableEnd = afterMarker.range(of: "</table>", options: .caseInsensitive)?.lowerBound ?? afterMarker.endIndex
        let rows = tableRows(in: String(afterMarker[..<tableEnd]))

        guard let headerIndex = rows.firstIndex(where: { row in row.contains { $0.contains("发震") } }) else {
            throw ProviderError.badFormat("速报目录表格没有表头")
        }
        let header = rows[headerIndex]
        func column(_ keywords: String...) -> Int? {
            header.firstIndex { title in keywords.contains { title.contains($0) } }
        }
        guard let timeColumn = column("发震"),
              let longitudeColumn = column("经度"),
              let latitudeColumn = column("纬度"),
              let magnitudeColumn = column("震级") else {
            throw ProviderError.badFormat("速报目录表格的列与预期不一致")
        }
        let depthColumn = column("深度")
        let placeColumn = column("位置", "地点")
        let typeColumn = column("类型")
        let catalogPage = QuakeSource.cenc.homepage

        var quakes: [Earthquake] = []
        var candidateRows = 0
        for row in rows[(headerIndex + 1)...] {
            guard row.count == header.count else { continue }
            candidateRows += 1
            func cell(_ index: Int?) -> String? {
                guard let index, row.indices.contains(index), !row[index].isEmpty else { return nil }
                return row[index]
            }
            guard let timeText = cell(timeColumn),
                  let time = timeFormatter.date(from: timeText),
                  let latitudeText = cell(latitudeColumn), let latitude = Double(latitudeText),
                  let longitudeText = cell(longitudeColumn), let longitude = Double(longitudeText),
                  let magnitudeText = cell(magnitudeColumn), let magnitude = Double(magnitudeText),
                  (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
                  (-2.0...10.0).contains(magnitude)
            else { continue }

            var depth: Double?
            if let depthText = cell(depthColumn), let value = Double(depthText), value >= 0 {
                depth = value
            }
            let digits = timeText.filter(\.isNumber)
            quakes.append(Earthquake(
                id: "cenc:\(digits)_\(latitudeText)_\(longitudeText)",
                source: .cenc,
                time: time,
                latitude: latitude,
                longitude: longitude,
                depthKm: depth,
                magnitude: magnitude,
                magnitudeType: nil,
                place: cell(placeColumn) ?? "未提供地名",
                originalPlace: nil,
                status: .unknown,
                detailURL: catalogPage,
                tsunamiFlag: false,
                eventType: cell(typeColumn)
            ))
        }
        if candidateRows > 0 && quakes.isEmpty {
            throw ProviderError.badFormat("速报目录里的记录无法识别")
        }

        var pageCount = 1
        if let pageCountPattern,
           let match = pageCountPattern.firstMatch(in: html, options: [], range: NSRange(html.startIndex..., in: html)),
           let range = Range(match.range(at: 1), in: html),
           let value = Int(html[range]) {
            pageCount = max(1, value)
        }

        quakes.sort { $0.time > $1.time }
        return Page(quakes: quakes, pageCount: pageCount)
    }
}
