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
    static func streamChat(config: AIConfig, system: String, user: String) -> AsyncThrowingStream<String, Error> {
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
                        "messages": [
                            ["role": "system", "content": system],
                            ["role": "user", "content": user],
                        ],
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
    1. 只依据用户消息里给出的地震目录数据作答，不要使用或编造数据里没有的信息，例如伤亡、损失、烈度、震感范围、成因断层等。数据里没有的，就明确说“给出的数据里没有这项信息”。
    2. 不要预测未来是否会发生地震，也不要推测余震的时间、地点和震级；被问到时，说明目前无法准确预测地震，并建议关注地震部门发布的权威信息。
    3. 这些数据是震后速报，不是地震预警；不要给出与“预警”有关的结论。
    4. 提到具体数字（次数、震级、深度、时间）时必须与数据一致；需要统计时请仔细核对。
    5. 可以解释专业名词（震级、震源深度、自动测定与正式测定等），解释要准确、通俗。
    6. 用简体中文回答，分点叙述，简明扼要，不要使用 Markdown 表格和标题符号。
    """

    /// 把地震列表整理成给模型看的文字。最多给出 limit 条（按列表顺序）。
    static func dataBlock(
        quakes: [Earthquake],
        rangeLabel: String,
        sourceName: String,
        home: HomeLocation?,
        includeDistance: Bool,
        limit: Int = 80
    ) -> String {
        var lines: [String] = []
        lines.append("数据来源：\(sourceName)。时间范围：\(rangeLabel)。时间均为北京时间。")
        lines.append("本范围内共有 \(quakes.count) 次地震记录" + (quakes.count > limit ? "，下面只列出其中 \(limit) 条。" : "，全部列出如下。"))
        lines.append("每行格式：发震时刻 | 震级 | 震源深度 | 地点 | 震中经纬度 | 测定类型" + (includeDistance && home != nil ? " | 距用户所在位置" : ""))

        for quake in quakes.prefix(limit) {
            var fields: [String] = [
                Fmt.fullTime.string(from: quake.time),
                "\(Fmt.magnitude(quake.magnitude)) 级",
                Fmt.depth(quake.depthKm),
                quake.nonNaturalType.map { "\(quake.place)（事件类型：\($0)）" } ?? quake.place,
                "\(Fmt.latitude(quake.latitude))，\(Fmt.longitude(quake.longitude))",
                quake.status.label ?? "未说明",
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

    /// 组合成发给模型的用户消息。
    static func userMessage(question: String, data: String) -> String {
        """
        以下是地震目录数据：
        \(data)

        请根据以上数据回答：\(question)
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
