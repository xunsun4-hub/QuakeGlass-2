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

// MARK: - 时间解析

/// 解析各机构接口里的 UTC 时间。
enum UTCTime {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    /// 解析不带时区偏移的 UTC 时间，例如
    /// “2026-12-07T13:12:15.62Z”“2026-12-06T12:21:42.346000”“2026-12-07T03:00:27”。
    static func parse(_ text: String) -> Date? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix("Z") || value.hasSuffix("z") { value.removeLast() }
        let halves = value.split(separator: "T", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        let dateParts = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        let timeParts = halves[1].split(separator: ":", omittingEmptySubsequences: false)
        guard dateParts.count == 3, timeParts.count == 3,
              let year = Int(dateParts[0]), let month = Int(dateParts[1]), let day = Int(dateParts[2]),
              let hour = Int(timeParts[0]), let minute = Int(timeParts[1]), let seconds = Double(timeParts[2]),
              (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), (0.0..<61.0).contains(seconds)
        else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let base = calendar.date(from: components) else { return nil }
        return base.addingTimeInterval(seconds)
    }

    /// 解析带时区偏移的时间，例如“2026-12-06T17:33:58+00:00”“2026-12-05T13:49:00+08:00”。
    static func parseWithOffset(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 生成请求参数里用的 UTC 时间，例如“2026-12-07T13:12:15”。
    static func queryString(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04ld-%02ld-%02ldT%02ld:%02ld:%02ld",
                      parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                      parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }
}

// MARK: - FDSN 标准接口（EMSC、GFZ、INGV、GeoNet、NRCan）

/// 国际数字地震台网联盟（FDSN）制定的地震事件查询接口，许多机构都按这个标准提供数据。
/// 这里用它的文本格式（format=text）：第一行是以 # 开头的列名，之后每行一条记录，用 | 分隔。
/// 各机构给出的列不完全一样，所以按列名取值，而不是按位置。
struct FDSNProvider: EarthquakeProvider {
    let source: QuakeSource
    /// 查询地址，例如 https://geofon.gfz.de/fdsnws/event/1/query
    let endpoint: String
    /// 只取这个震级及以上的记录。
    let minimumMagnitude: Double
    /// 这个机构的接口是否支持 limit 参数（GeoNet 不支持）。
    let supportsLimit: Bool

    static let limit = 1000

    static func requestURL(endpoint: String, minimumMagnitude: Double, supportsLimit: Bool,
                           range: TimeRange, now: Date = Date()) -> URL? {
        var components = URLComponents(string: endpoint)
        // 起始时间比界面要显示的范围早一小时，留一点余量。
        let start = range.cutoff(now: now).addingTimeInterval(-3600)
        var items = [
            URLQueryItem(name: "starttime", value: UTCTime.queryString(start)),
            URLQueryItem(name: "minmagnitude", value: String(minimumMagnitude)),
            URLQueryItem(name: "orderby", value: "time"),
            URLQueryItem(name: "format", value: "text"),
        ]
        if supportsLimit {
            items.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        components?.queryItems = items
        return components?.url
    }

    func fetch(range: TimeRange) async throws -> FetchResult {
        guard let url = FDSNProvider.requestURL(endpoint: endpoint, minimumMagnitude: minimumMagnitude,
                                                supportsLimit: supportsLimit, range: range) else {
            throw ProviderError.badFormat("地址无效")
        }
        let data = try await Network.get(url)
        let quakes = try FDSNProvider.parse(data, source: source)
        var note: String?
        if supportsLimit && quakes.count >= FDSNProvider.limit {
            note = "\(source.shortName) 这段时间的记录较多，只取回了最新的 \(quakes.count) 条"
        }
        return FetchResult(quakes: quakes, note: note)
    }

    /// FDSN 标准规定的事件类型里，常见的几种对应的中文。
    static func eventTypeLabel(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "", "not reported", "outside of network interest": return nil
        case "earthquake": return "天然地震"
        case "explosion": return "爆炸"
        case "quarry blast": return "采石场爆破"
        case "mining explosion", "mine collapse", "mining event": return "矿山事件"
        case "induced or triggered event", "induced earthquake": return "诱发地震"
        case "anthropogenic event": return "人为事件"
        case "nuclear explosion": return "核爆炸"
        case "landslide": return "滑坡"
        case "collapse": return "塌陷"
        case "sonic boom": return "音爆"
        case "other event", "other": return "其他事件"
        default: return raw
        }
    }

    /// 解析 FDSN 文本格式。没有任何记录（空内容）时返回空列表。
    static func parse(_ data: Data, source: QuakeSource) throws -> [Earthquake] {
        if data.isEmpty { return [] }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ProviderError.badFormat("编码不是 UTF-8")
        }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let headerLine = lines.first(where: { $0.hasPrefix("#") }) else {
            throw ProviderError.badFormat("没有列名行，不是 FDSN 文本格式")
        }
        let columns = headerLine.dropFirst().split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func index(_ name: String) -> Int? { columns.firstIndex(of: name) }
        guard let idColumn = index("eventid"), let timeColumn = index("time"),
              let latitudeColumn = index("latitude"), let longitudeColumn = index("longitude"),
              let magnitudeColumn = index("magnitude") else {
            throw ProviderError.badFormat("列名与 FDSN 文本格式不一致")
        }
        let depthColumn = index("depth/km")
        let typeColumn = index("magtype")
        let placeColumn = index("eventlocationname")
        let eventTypeColumn = index("eventtype")

        var quakes: [Earthquake] = []
        var candidates = 0
        var skipped = 0
        for line in lines where !line.hasPrefix("#") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 5 else { continue }
            candidates += 1
            func cell(_ column: Int?) -> String? {
                guard let column, cells.indices.contains(column), !cells[column].isEmpty else { return nil }
                return cells[column]
            }
            guard let eventID = cell(idColumn),
                  let timeText = cell(timeColumn), let time = UTCTime.parse(timeText),
                  let latitudeText = cell(latitudeColumn), let latitude = Double(latitudeText),
                  let longitudeText = cell(longitudeColumn), let longitude = Double(longitudeText),
                  let magnitudeText = cell(magnitudeColumn), let magnitude = Double(magnitudeText),
                  (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
                  (-2.0...10.0).contains(magnitude)
            else { continue }

            let rawEventType = cell(eventTypeColumn) ?? ""
            // 标准里的“not existing”表示这条记录已被撤销；
            // “outside of network interest”是该台网记录到的、不在它关注范围内的远处地震，不作为它的结果。
            let loweredEventType = rawEventType.lowercased()
            if loweredEventType == "not existing" || loweredEventType == "outside of network interest" {
                skipped += 1
                continue
            }
            var eventType = eventTypeLabel(rawEventType)

            var place = cell(placeColumn) ?? "未提供地名"
            var originalPlace: String?
            if source == .nrcan {
                // 加拿大的地名是“英文/法文”两种写法，只保留英文；疑似工业活动相关的事件会写在地名里。
                let english = place.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? place
                if english != place { originalPlace = place }
                place = english
                let marker = "Suspected industry-related event, "
                if place.hasPrefix(marker) {
                    place = String(place.dropFirst(marker.count))
                    eventType = "疑似与工业活动有关"
                }
            }

            var depth: Double?
            if let depthText = cell(depthColumn), let value = Double(depthText), value >= 0 {
                depth = value
            }

            var detailURL: URL?
            switch source {
            case .emsc: detailURL = URL(string: "https://www.seismicportal.eu/eventdetails.html?unid=\(eventID)")
            case .gfz: detailURL = URL(string: "https://geofon.gfz.de/eqinfo/event.php?id=\(eventID)")
            case .ingv: detailURL = URL(string: "https://terremoti.ingv.it/event/\(eventID)")
            case .geonet: detailURL = URL(string: "https://www.geonet.org.nz/earthquake/\(eventID)")
            default: detailURL = nil
            }

            quakes.append(Earthquake(
                id: "\(source.rawValue):\(eventID)",
                source: source,
                time: time,
                latitude: latitude,
                longitude: longitude,
                depthKm: depth,
                magnitude: magnitude,
                magnitudeType: cell(typeColumn),
                place: place,
                originalPlace: originalPlace,
                status: .unknown,
                detailURL: detailURL ?? source.homepage,
                tsunamiFlag: false,
                eventType: eventType
            ))
        }
        if candidates > 0 && quakes.isEmpty && skipped == 0 {
            throw ProviderError.badFormat("记录无法识别")
        }
        quakes.sort { $0.time > $1.time }
        return quakes
    }
}

// MARK: - 澳大利亚地球科学局（GA）

/// 澳大利亚地球科学局的“最近七天地震”图层（GeoJSON）。
struct GAProvider: EarthquakeProvider {
    let source = QuakeSource.ga
    static let minimumMagnitude = 3.5
    static let address = "https://earthquakes.ga.gov.au/geoserver/earthquakes/wfs?service=WFS&request=getfeature&typeNames=earthquakes:earthquakes_seven_days&outputFormat=application/json"

    func fetch(range: TimeRange) async throws -> FetchResult {
        guard let url = URL(string: GAProvider.address) else { throw ProviderError.badFormat("地址无效") }
        let data = try await Network.get(url)
        return FetchResult(quakes: try GAProvider.parse(data), note: nil)
    }

    static func parse(_ data: Data) throws -> [Earthquake] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            throw ProviderError.badFormat("不是预期的 GeoJSON")
        }
        var quakes: [Earthquake] = []
        for feature in features {
            guard let properties = feature["properties"] as? [String: Any],
                  let eventID = properties["event_id"] as? String,
                  // origin_time 是 UTC；同一条记录里的 epicentral_time 实际是当地时间，不能用。
                  let timeText = properties["origin_time"] as? String, let time = UTCTime.parse(timeText),
                  let latitude = (properties["latitude"] as? NSNumber)?.doubleValue,
                  let longitude = (properties["longitude"] as? NSNumber)?.doubleValue,
                  let magnitude = (properties["preferred_magnitude"] as? NSNumber)?.doubleValue,
                  (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
                  (-2.0...10.0).contains(magnitude), magnitude >= minimumMagnitude
            else { continue }

            var depth: Double?
            if let value = (properties["depth"] as? NSNumber)?.doubleValue, value >= 0 { depth = value }
            let mode = (properties["evaluation_mode"] as? String ?? "").lowercased()
            let evaluation = (properties["evaluation_status"] as? String ?? "").lowercased()
            var status = ReviewStatus.unknown
            if mode == "automatic" {
                status = .automatic
            } else if mode == "manual" || evaluation == "reviewed" || evaluation == "confirmed" || evaluation == "final" {
                status = .reviewed
            }
            quakes.append(Earthquake(
                id: "ga:\(eventID)",
                source: .ga,
                time: time,
                latitude: latitude,
                longitude: longitude,
                depthKm: depth,
                magnitude: (magnitude * 10).rounded() / 10,
                magnitudeType: properties["preferred_magnitude_type"] as? String,
                place: (properties["description"] as? String) ?? "未提供地名",
                originalPlace: nil,
                status: status,
                detailURL: URL(string: "https://earthquakes.ga.gov.au/event/\(eventID)") ?? QuakeSource.ga.homepage,
                tsunamiFlag: false
            ))
        }
        quakes.sort { $0.time > $1.time }
        return quakes
    }
}

// MARK: - 印度尼西亚 BMKG

/// 印度尼西亚气象气候和地球物理局公开数据里的“最近的较大地震”列表（最近 15 条）。
struct BMKGProvider: EarthquakeProvider {
    let source = QuakeSource.bmkg
    static let address = "https://data.bmkg.go.id/DataMKG/TEWS/gempaterkini.json"

    func fetch(range: TimeRange) async throws -> FetchResult {
        guard let url = URL(string: BMKGProvider.address) else { throw ProviderError.badFormat("地址无效") }
        let data = try await Network.get(url)
        return FetchResult(quakes: try BMKGProvider.parse(data), note: nil)
    }

    /// 印尼语的方位词。
    private static let directions: [String: String] = [
        "utara": "北", "selatan": "南", "timur": "东", "barat": "西",
        "timurlaut": "东北", "tenggara": "东南", "baratdaya": "西南", "baratlaut": "西北",
    ]

    /// 把“74 km BaratLaut ROTENDAO-NTT”改写成“ROTENDAO-NTT 西北方向 74 公里”；认不出的原样返回。
    static func localizedPlace(_ raw: String) -> String {
        let parts = raw.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 4, Double(parts[0]) != nil, parts[1].lowercased() == "km",
              let direction = directions[parts[2].lowercased()] else { return raw }
        return "\(parts[3]) \(direction)方向 \(parts[0]) 公里"
    }

    static func parse(_ data: Data) throws -> [Earthquake] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["Infogempa"] as? [String: Any],
              let items = info["gempa"] as? [[String: Any]] else {
            throw ProviderError.badFormat("不是预期的 JSON 结构")
        }
        var quakes: [Earthquake] = []
        for item in items {
            guard let timeText = item["DateTime"] as? String, let time = UTCTime.parseWithOffset(timeText),
                  let coordinates = item["Coordinates"] as? String,
                  let magnitudeText = item["Magnitude"] as? String, let magnitude = Double(magnitudeText)
            else { continue }
            let pair = coordinates.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, let latitude = Double(pair[0]), let longitude = Double(pair[1]),
                  (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
                  (-2.0...10.0).contains(magnitude)
            else { continue }

            var depth: Double?
            if let depthText = item["Kedalaman"] as? String,
               let number = depthText.split(separator: " ").first, let value = Double(number), value >= 0 {
                depth = value
            }
            let rawPlace = (item["Wilayah"] as? String) ?? ""
            let place = rawPlace.isEmpty ? "未提供地名" : localizedPlace(rawPlace)
            quakes.append(Earthquake(
                id: "bmkg:\(timeText.filter(\.isNumber))_\(pair[0])_\(pair[1])",
                source: .bmkg,
                time: time,
                latitude: latitude,
                longitude: longitude,
                depthKm: depth,
                magnitude: magnitude,
                magnitudeType: nil,
                place: place,
                originalPlace: place == rawPlace ? nil : rawPlace,
                status: .unknown,
                detailURL: QuakeSource.bmkg.homepage,
                tsunamiFlag: false
            ))
        }
        if !items.isEmpty && quakes.isEmpty {
            throw ProviderError.badFormat("记录无法识别")
        }
        quakes.sort { $0.time > $1.time }
        return quakes
    }
}

// MARK: - 香港天文台

/// 香港天文台开放数据里的“全球强烈地震速报”，只提供最近的一条。
struct HKOProvider: EarthquakeProvider {
    let source = QuakeSource.hko
    static let address = "https://data.weather.gov.hk/weatherAPI/opendata/earthquake.php?dataType=qem&lang=sc"

    func fetch(range: TimeRange) async throws -> FetchResult {
        guard let url = URL(string: HKOProvider.address) else { throw ProviderError.badFormat("地址无效") }
        let data = try await Network.get(url)
        return FetchResult(quakes: try HKOProvider.parse(data), note: nil)
    }

    /// 没有速报时接口返回空对象 {}，这时返回空列表。
    static func parse(_ data: Data) throws -> [Earthquake] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.badFormat("不是合法的 JSON")
        }
        if root.isEmpty { return [] }
        guard let latitude = (root["lat"] as? NSNumber)?.doubleValue,
              let longitude = (root["lon"] as? NSNumber)?.doubleValue,
              let magnitude = (root["mag"] as? NSNumber)?.doubleValue,
              let timeText = root["ptime"] as? String, let time = UTCTime.parseWithOffset(timeText),
              (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
              (-2.0...10.0).contains(magnitude)
        else {
            throw ProviderError.badFormat("速报内容无法识别")
        }
        let region = (root["region"] as? String) ?? ""
        return [Earthquake(
            id: "hko:\(timeText.filter(\.isNumber))",
            source: .hko,
            time: time,
            latitude: latitude,
            longitude: longitude,
            depthKm: nil,
            magnitude: magnitude,
            magnitudeType: nil,
            place: region.isEmpty ? "未提供地名" : region,
            originalPlace: nil,
            status: .unknown,
            detailURL: QuakeSource.hko.homepage,
            tsunamiFlag: false
        )]
    }
}

// MARK: - 各来源对应的取数方式

enum ProviderFactory {
    static func provider(for source: QuakeSource) -> any EarthquakeProvider {
        switch source {
        case .cenc:
            return CENCProvider()
        case .usgs:
            return USGSProvider()
        case .emsc:
            return FDSNProvider(source: .emsc, endpoint: "https://www.seismicportal.eu/fdsnws/event/1/query",
                                minimumMagnitude: 4.5, supportsLimit: true)
        case .gfz:
            return FDSNProvider(source: .gfz, endpoint: "https://geofon.gfz.de/fdsnws/event/1/query",
                                minimumMagnitude: 4.5, supportsLimit: true)
        case .ga:
            return GAProvider()
        case .bmkg:
            return BMKGProvider()
        case .geonet:
            return FDSNProvider(source: .geonet, endpoint: "https://service.geonet.org.nz/fdsnws/event/1/query",
                                minimumMagnitude: 4.0, supportsLimit: false)
        case .ingv:
            return FDSNProvider(source: .ingv, endpoint: "https://webservices.ingv.it/fdsnws/event/1/query",
                                minimumMagnitude: 3.5, supportsLimit: true)
        case .nrcan:
            return FDSNProvider(source: .nrcan, endpoint: "https://www.earthquakescanada.nrcan.gc.ca/fdsnws/event/1/query",
                                minimumMagnitude: 3.5, supportsLimit: true)
        case .hko:
            return HKOProvider()
        }
    }
}
