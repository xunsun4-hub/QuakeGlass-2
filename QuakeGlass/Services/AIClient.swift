import Foundation
import Security

/// 把 API Key 保存在系统钥匙串里（不写进偏好设置文件）。
enum KeychainStore {
    private static let service = "local.zhenji.QuakeGlass.ai"
    private static let account = "apiKey"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func readAPIKey() -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }

    /// 保存 API Key；传入空字符串表示删除。返回是否成功。
    @discardableResult
    static func saveAPIKey(_ value: String) -> Bool {
        SecItemDelete(baseQuery as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        var query = baseQuery
        query[kSecValueData as String] = Data(trimmed.utf8)
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
}

/// 模型接口的连接设置。使用 OpenAI 兼容接口，本机的 Ollama 和多数云端服务都支持。
struct AIConfig: Sendable {
    var baseURL: String
    var model: String
    var apiKey: String

    static func current(defaults: UserDefaults = .standard) -> AIConfig {
        AIConfig(
            baseURL: defaults.string(forKey: PrefKey.aiBaseURL) ?? PrefDefault.aiBaseURL,
            model: defaults.string(forKey: PrefKey.aiModel) ?? "",
            apiKey: KeychainStore.readAPIKey()
        )
    }

    private var trimmedBase: String {
        var text = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// 拼出接口地址，例如 endpoint("/models")。
    func endpoint(_ path: String) -> URL? {
        guard !trimmedBase.isEmpty, let url = URL(string: trimmedBase + path),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    /// 接口是否在本机上。数据只在本机处理时，不会发给任何第三方。
    var isLocal: Bool {
        guard let host = URL(string: trimmedBase)?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    /// 用于界面显示的简短说明，例如“qwen3:8b @ localhost”。
    var summary: String {
        let host = URL(string: trimmedBase)?.host ?? "未设置地址"
        return model.isEmpty ? "未选择模型 @ \(host)" : "\(model) @ \(host)"
    }
}

enum AIError: LocalizedError {
    case badAddress
    case noModel
    case http(Int, String)
    case badResponse
    case emptyAnswer

    var errorDescription: String? {
        switch self {
        case .badAddress:
            return "接口地址无效，应以 http:// 或 https:// 开头"
        case .noModel:
            return "还没有选择模型，请先到“设置 › 智能分析”里选择"
        case .http(let code, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "接口返回 HTTP \(code)" : "接口返回 HTTP \(code)：\(trimmed.prefix(300))"
        case .badResponse:
            return "接口返回的内容无法识别"
        case .emptyAnswer:
            return "模型没有返回内容"
        }
    }
}

/// OpenAI 兼容接口的最小客户端：列出模型、流式对话。
/// 对话里的一段：系统提示、用户的话或模型的回答。
struct ChatTurn: Sendable, Equatable {
    enum Role: String, Sendable {
        case system
        case user
        case assistant
    }

    var role: Role
    var content: String
}

enum AIClient {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()

    private static func authorize(_ request: inout URLRequest, with config: AIConfig) {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    /// 把连接错误转成中文说明。
    static func describe(_ error: Error, config: AIConfig) -> String {
        if let aiError = error as? AIError {
            return aiError.errorDescription ?? "未知错误"
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return config.isLocal
                    ? "连不上本机的模型服务。请确认 Ollama 已经启动。"
                    : "连不上模型服务，请检查接口地址和网络。"
            case .timedOut:
                return "模型响应超时"
            case .cancelled:
                return "已停止"
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }

    /// 列出接口上可用的模型（GET /models）。
    static func listModels(config: AIConfig) async throws -> [String] {
        guard let url = config.endpoint("/models") else { throw AIError.badAddress }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        authorize(&request, with: config)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AIError.http(http.statusCode, String(data: data.prefix(600), encoding: .utf8) ?? "")
        }
        return try parseModelList(data)
    }

    /// 解析 /models 的返回：{"object":"list","data":[{"id":"模型名"}, …]}
    static func parseModelList(_ data: Data) throws -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dictionary = object as? [String: Any],
              let list = dictionary["data"] as? [[String: Any]]
        else { throw AIError.badResponse }
        return list.compactMap { $0["id"] as? String }.sorted()
    }

    /// 从一行流式数据（SSE）里取出新增的文字。
    /// 返回 nil 表示这一行没有正文；done 为 true 表示流结束。
    static func parseStreamLine(_ line: String) -> (text: String?, done: Bool) {
        guard line.hasPrefix("data:") else { return (nil, false) }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return (nil, true) }
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dictionary = object as? [String: Any],
              let choices = dictionary["choices"] as? [[String: Any]],
              let delta = choices.first?["delta"] as? [String: Any],
              let piece = delta["content"] as? String,
              !piece.isEmpty
        else { return (nil, false) }
        return (piece, false)
    }

    /// 流式对话（POST /chat/completions，stream = true）。逐段产出模型生成的文字。
    /// 发起一次对话并逐段返回模型的输出。turns 按顺序给出系统提示、历史对话和这次的问题。
    static func streamChat(config: AIConfig, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = config.endpoint("/chat/completions") else { throw AIError.badAddress }
                    guard !config.model.isEmpty else { throw AIError.noModel }

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    authorize(&request, with: config)

                    let body: [String: Any] = [
                        "model": config.model,
                        "stream": true,
                        "messages": turns.map { ["role": $0.role.rawValue, "content": $0.content] },
                    ]
                    request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var detail = ""
                        for try await line in bytes.lines {
                            detail += line
                            if detail.count > 600 { break }
                        }
                        throw AIError.http(http.statusCode, detail)
                    }

                    var produced = false
                    for try await line in bytes.lines {
                        let parsed = parseStreamLine(line)
                        if let text = parsed.text {
                            produced = true
                            continuation.yield(text)
                        }
                        if parsed.done { break }
                    }
                    if !produced { throw AIError.emptyAnswer }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

/// 给模型的提示词。
enum AnalysisPrompt {
    /// 系统提示：把模型限制在“解读已有数据”的范围内。
    static let system = """
    你是一个地震数据解读助手，服务对象是普通公众。请严格遵守以下规则：
    1. 只依据下面给出的地震目录数据作答，不要使用或编造数据里没有的信息，例如伤亡、损失、烈度、震感范围、成因断层等。数据里没有的，就明确说“给出的数据里没有这项信息”。
    2. 不要预测未来是否会发生地震，也不要推测余震的时间、地点和震级；被问到时，说明目前无法准确预测地震，并建议关注地震部门发布的权威信息。
    3. 这些数据是震后速报，不是地震预警；不要给出与“预警”有关的结论。
    4. 提到具体数字（次数、震级、深度、时间）时必须与数据一致；次数等统计优先使用数据开头已经给出的统计结果，不要自己重新数。
    5. 不同机构对同一次地震测定的震级、位置略有差别是正常的，原因是使用的台站、方法和震级类型不同；被问到时如实说明，不要评判哪家更准。
    6. 可以解释专业名词（震级、震源深度、自动测定与正式测定等），解释要准确、通俗。
    7. 用简体中文回答，简明扼要，不要使用 Markdown 表格和标题符号。
    """

    /// 一次最多给模型多少条记录。本机模型的上下文长度有限，给得太多反而会被截断。
    static let defaultLimit = 40

    /// 把地震列表整理成给模型看的文字：先给统计结果，再列出记录。
    /// 记录多于 limit 条时，只列出其中震级最大的 limit 条（仍按时间从新到旧排列）。
    static func dataBlock(
        quakes: [Earthquake],
        rangeLabel: String,
        sourceName: String,
        mergedSources: Bool = false,
        minMagnitude: Double = 0,
        home: HomeLocation?,
        includeDistance: Bool,
        limit: Int = AnalysisPrompt.defaultLimit
    ) -> String {
        var lines: [String] = []
        lines.append("数据来源：\(sourceName)。时间范围：\(rangeLabel)。时间均为北京时间。")
        if mergedSources {
            lines.append("多家机构报告的同一次地震已经合并成一条，参数取自排在最前面的机构，括号里是其他机构给出的震级。")
        }
        if minMagnitude > 0 {
            lines.append("按用户的筛选设置，只包含 \(Fmt.magnitude(minMagnitude)) 级及以上的地震。")
        }

        // 统计结果由程序算好，避免模型自己数错。
        lines.append("统计：本范围内共有 \(quakes.count) 次地震记录。")
        if !quakes.isEmpty {
            let stats = QuakeStats(quakes: quakes, rangeSeconds: 86_400)
            let bands = zip(MagnitudeStyle.bands, stats.magnitudeCounts).map { "\($0.label) \($1) 次" }.joined(separator: "，")
            lines.append("按震级：\(bands)。")
            if let largest = quakes.max(by: { $0.magnitude < $1.magnitude }) {
                lines.append("最大的一次：\(Fmt.fullTime.string(from: largest.time))，\(largest.place)，\(Fmt.magnitude(largest.magnitude)) 级，震源深度 \(Fmt.depth(largest.depthKm))。")
            }
            let domestic = quakes.filter { $0.source == .cenc && RegionClassifier.region(for: $0) != RegionClassifier.otherLabel }
            lines.append("其中中国地震台网速报目录记录的国内地震：\(domestic.count) 次。")
            if includeDistance, let home {
                let nearest = quakes.min { first, second in
                    Geo.distanceKm(from: home.coordinate, to: first.coordinate) < Geo.distanceKm(from: home.coordinate, to: second.coordinate)
                }
                if let nearest {
                    lines.append("离用户所在位置最近的一次：\(Fmt.fullTime.string(from: nearest.time))，\(nearest.place)，\(Fmt.magnitude(nearest.magnitude)) 级，\(Fmt.roundedDistance(Geo.distanceKm(from: home.coordinate, to: nearest.coordinate)))。")
                }
            }
        }

        var listed = quakes
        if quakes.count > limit {
            let chosen = Set(quakes.sorted { $0.magnitude > $1.magnitude }.prefix(limit).map(\.id))
            listed = quakes.filter { chosen.contains($0.id) }
            lines.append("记录较多，下面只列出其中震级最大的 \(listed.count) 条。")
        } else {
            lines.append("全部记录如下。")
        }
        lines.append("每行格式：发震时刻 | 震级 | 震源深度 | 地点 | 震中经纬度 | 机构（括号里是其他机构给出的震级）" + (includeDistance && home != nil ? " | 距用户所在位置" : ""))

        for quake in listed {
            var agency = quake.source.shortName
            if !quake.alternates.isEmpty {
                let others = quake.alternates.map { "\($0.source.shortName) \(Fmt.magnitude($0.magnitude))" }.joined(separator: "，")
                agency += "（\(others)）"
            }
            var fields: [String] = [
                Fmt.fullTime.string(from: quake.time),
                "\(Fmt.magnitude(quake.magnitude)) 级",
                Fmt.depth(quake.depthKm),
                quake.nonNaturalType.map { "\(quake.place)（事件类型：\($0)）" } ?? quake.place,
                "\(Fmt.latitude(quake.latitude))，\(Fmt.longitude(quake.longitude))",
                agency,
            ]
            if includeDistance, let home {
                fields.append(Fmt.roundedDistance(Geo.distanceKm(from: home.coordinate, to: quake.coordinate)))
            }
            lines.append(fields.joined(separator: " | "))
        }
        if quakes.isEmpty {
            lines.append("（没有记录）")
        }
        return lines.joined(separator: "\n")
    }

    /// 系统提示加上当前数据，作为对话的第一段。
    static func systemTurn(data: String) -> ChatTurn {
        ChatTurn(role: .system, content: system + "\n\n以下是当前的地震目录数据：\n" + data)
    }

    /// 每日简报的要求。
    static let briefingRequest = """
    请写一份简短的地震简报，不超过 6 句话，按下面的顺序：
    1. 这段时间一共多少次地震，各震级档分别多少次（直接使用统计结果）。
    2. 最大的一次：时刻、地点、震级、深度。
    3. 国内的情况（使用统计里“国内地震”的次数；如果有，点出其中最大的一次）。
    4. 如果统计里给出了离用户最近的一次，说明它有多远。
    最后单独用一句话提醒：这是震后速报，不是地震预警。不要预测，不要推测伤亡和震感。
    """

    /// 请模型解读某一次地震。
    static func insightRequest(for quake: Earthquake) -> String {
        var description = "\(Fmt.fullTime.string(from: quake.time))（北京时间），\(quake.place)，\(Fmt.magnitude(quake.magnitude)) 级，震源深度 \(Fmt.depth(quake.depthKm))，来源 \(quake.source.shortName)"
        if !quake.alternates.isEmpty {
            let others = quake.alternates.map { "\($0.source.shortName) \(Fmt.magnitude($0.magnitude)) 级" }.joined(separator: "，")
            description += "；其他机构：\(others)"
        }
        return """
        请解读这一次地震：\(description)。
        用不超过 4 句话说明：它在当前列表里算大还是小；列表里同一地区最近是否还有别的地震；如果数据里给出了它离用户的距离，说明有多远；震源深度属于浅源、中源还是深源（浅于 70 千米为浅源，70 到 300 千米为中源，深于 300 千米为深源）。
        不要推测伤亡、损失和震感，不要预测余震。
        """
    }

    /// 去掉部分模型输出里的“思考过程”标记（<think>…</think>），只保留正式回答。
    static func visibleText(from raw: String) -> String {
        var text = raw
        while let start = text.range(of: "<think>") {
            if let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                // 思考还没结束：暂时不显示这一段。
                text.removeSubrange(start.lowerBound..<text.endIndex)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 把模型的回答整理成适合在对话气泡里显示的样子。
enum ChatText {
    /// 标题行（以 # 开头）改成加粗的一行；“- ”“* ”“+ ”开头的列表统一换成“• ”。
    static func displayMarkdown(_ text: String) -> String {
        var lines: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            let indentCount = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count
            let indent = String(rawLine.prefix(indentCount))
            let body = String(rawLine.dropFirst(indentCount))
            if body.hasPrefix("#") {
                let title = String(body.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
                lines.append(title.isEmpty ? "" : "**\(title)**")
            } else if body.hasPrefix("- ") || body.hasPrefix("* ") || body.hasPrefix("+ ") {
                lines.append(indent + "• " + String(body.dropFirst(2)))
            } else {
                lines.append(rawLine)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 再把行内的加粗、行内代码等 Markdown 转成带样式的文字；换行原样保留。
    static func attributed(_ text: String) -> AttributedString {
        let prepared = displayMarkdown(text)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: prepared, options: options)) ?? AttributedString(prepared)
    }
}
