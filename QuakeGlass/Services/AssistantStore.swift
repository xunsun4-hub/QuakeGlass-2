import Foundation
import Observation

/// 交给模型的数据范围：当前列表里的地震，以及相关说明。
struct AnalysisContext {
    var quakes: [Earthquake]
    var rangeLabel: String
    /// 取到数据的来源，例如“中国地震台网、USGS、EMSC”。
    var sourceName: String
    /// 是否有多个来源（同一次地震已合并）。
    var mergedSources: Bool
    /// 主窗口里设置的最低震级；0 表示不筛选。
    var minMagnitude: Double
    var home: HomeLocation?
    var includeDistance: Bool

    /// 界面上用的一句话说明，例如“今日 · 42 次地震 · 中国地震台网、USGS”。
    var summary: String {
        var text = "\(rangeLabel) · \(quakes.count) 次地震"
        if minMagnitude > 0 {
            text += "（\(Fmt.magnitude(minMagnitude)) 级及以上）"
        }
        return text + " · \(sourceName)"
    }

    var dataBlock: String {
        AnalysisPrompt.dataBlock(quakes: quakes, rangeLabel: rangeLabel, sourceName: sourceName,
                                 mergedSources: mergedSources, minMagnitude: minMagnitude,
                                 home: home, includeDistance: includeDistance)
    }
}

/// 智能分析的状态：对话内容、正在进行的回答，以及“主动服务”。
///
/// 主动服务指两件事，都由本应用自己发起、不需要用户提问：
/// 1. 每天北京时间 7 点以后第一次取到数据时，按主窗口当前的时间范围生成一份简报；
/// 2. 有新地震触发提醒时，自动生成一段解读。
/// 默认只在接口位于本机（例如 Ollama）时才会主动调用；远程接口需要用户在设置里另外允许。
@MainActor
@Observable
final class AssistantStore {
    struct Message: Identifiable, Equatable {
        enum Role: Equatable {
            case user
            case assistant
        }

        enum Kind: Equatable {
            /// 用户提问和对应的回答。
            case chat
            /// 简报；automatic 表示是主动服务生成的。
            case briefing(automatic: Bool)
            /// 对某一次地震的解读；automatic 表示是主动服务生成的。
            case insight(quakeID: String, title: String, automatic: Bool)

            var isAutomatic: Bool {
                switch self {
                case .chat:
                    return false
                case .briefing(let automatic):
                    return automatic
                case .insight(_, _, let automatic):
                    return automatic
                }
            }
        }

        let id = UUID()
        var role: Role
        var kind: Kind
        /// 模型输出的原文（可能含思考过程标记）；用户消息就是用户输入的文字。
        var raw = ""
        /// 生成这条回答时依据的数据范围，例如“今日 · 42 次地震 · USGS”。
        var scope: String?
        var date = Date()
        var isStreaming = false
        var errorText: String?

        /// 给人看的文字。
        var text: String {
            role == .assistant ? AnalysisPrompt.visibleText(from: raw) : raw
        }

        /// 模型已经开始工作，但还没有输出可以显示的文字。
        var isThinking: Bool {
            isStreaming && text.isEmpty
        }
    }

    private enum Job {
        /// 回答用户的提问。userMessageID 是这次提问在对话里的那条消息。
        case chat(question: String, kind: Message.Kind, userMessageID: UUID)
        case briefing(automatic: Bool)
        case insight(Earthquake)

        var isProactiveInsight: Bool {
            if case .insight = self {
                return true
            }
            return false
        }

        /// 是否是用户自己要求的（提问、解读、手动生成简报）。
        var isUserInitiated: Bool {
            switch self {
            case .chat:
                return true
            case .briefing(let automatic):
                return !automatic
            case .insight:
                return false
            }
        }
    }

    private(set) var messages: [Message] = []
    private(set) var isBusy = false
    /// 用户还没看过的主动消息条数。
    private(set) var unread = 0
    /// 各次地震的解读（地震编号 → 文字），供详情面板显示。
    private(set) var insights: [String: String] = [:]

    /// 对话窗口是否正开着。打开时，未读数清零。
    @ObservationIgnored var isVisible = false {
        didSet {
            if isVisible {
                unread = 0
            }
        }
    }

    @ObservationIgnored private weak var quakeStore: QuakeStore?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var queue: [Job] = []
    /// 已经生成过自动简报的日期（北京时间，例如“2026-12-07”）。
    @ObservationIgnored private var briefedDay: String?
    private let defaults: UserDefaults

    /// 每次请求里最多带上几组之前的问答。
    private static let historyPairs = 3
    /// 排队等待的自动解读最多几条；更多时丢弃最早的。
    private static let maxQueuedInsights = 3
    /// 对话里最多保留多少条消息。
    private static let maxMessages = 200

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: 连接数据

    /// 接到数据中心上：之后每次刷新、每次提醒都会通知这里。重复调用没有副作用。
    func attach(to store: QuakeStore) {
        guard quakeStore !== store else { return }
        quakeStore = store
        store.onRefreshed = { [weak self] in
            self?.dataRefreshed()
        }
        store.onAlert = { [weak self] quake, _ in
            self?.alertRaised(for: quake)
        }
    }

    /// 当前列表对应的数据范围（与主窗口的时间范围、震级筛选一致）。
    func currentContext() -> AnalysisContext {
        let range = TimeRange(rawValue: defaults.string(forKey: PrefKey.timeRange) ?? "") ?? PrefDefault.timeRange
        let minimum = defaults.double(forKey: PrefKey.minMagnitudeShown)
        let cutoff = range.cutoff()
        let all = quakeStore?.quakes ?? []
        let sources = quakeStore?.activeSources ?? []
        return AnalysisContext(
            quakes: all.filter { $0.time >= cutoff && $0.magnitude >= minimum },
            rangeLabel: range.label,
            sourceName: SourceSelection.summary(sources),
            mergedSources: sources.count > 1,
            minMagnitude: minimum,
            home: HomeLocation.current(from: defaults),
            includeDistance: defaults.bool(forKey: PrefKey.aiIncludeDistance)
        )
    }

    /// 最近一条主动生成、已经完成的消息（简报或解读），用于主窗口上的提示。
    var latestAutomatic: Message? {
        messages.last { $0.kind.isAutomatic && !$0.isStreaming && $0.errorText == nil && !$0.text.isEmpty }
    }

    // MARK: 用户操作

    /// 提问。
    func send(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let message = Message(role: .user, kind: .chat, raw: trimmed)
        messages.append(message)
        enqueue(.chat(question: trimmed, kind: .chat, userMessageID: message.id))
    }

    /// 请模型解读某一次地震（用户在详情里点了“智能解读”）。
    func explain(_ quake: Earthquake) {
        let title = "\(Fmt.magnitude(quake.magnitude)) 级 · \(quake.place)"
        let message = Message(role: .user, kind: .chat, raw: "请解读这次地震：\(title)")
        messages.append(message)
        enqueue(.chat(question: AnalysisPrompt.insightRequest(for: quake),
                      kind: .insight(quakeID: quake.id, title: title, automatic: false),
                      userMessageID: message.id))
    }

    /// 立即按当前列表生成一份简报（用户主动要求）。
    func requestBriefing() {
        enqueue(.briefing(automatic: false))
    }

    /// 停止正在进行的回答。
    func stop() {
        task?.cancel()
        task = nil
        if let index = messages.lastIndex(where: { $0.isStreaming }) {
            messages[index].isStreaming = false
            if messages[index].text.isEmpty {
                messages.remove(at: index)
            } else {
                messages[index].errorText = "已停止"
            }
        }
        isBusy = false
        runNext()
    }

    /// 清空对话，重新开始。
    func clear() {
        task?.cancel()
        task = nil
        queue.removeAll()
        messages.removeAll()
        isBusy = false
        unread = 0
    }

    /// 最后一个问题重新回答一遍。
    func regenerate() {
        guard canRegenerate, let index = messages.lastIndex(where: { $0.role == .user }) else { return }
        let question = messages[index].raw
        let userMessageID = messages[index].id
        let lastKind = messages.last?.kind ?? .chat
        messages.removeSubrange((index + 1)...)
        if let quakeID = insightQuakeID(lastKind),
           let quake = quakeStore?.quakes.first(where: { $0.id == quakeID }) {
            enqueue(.chat(question: AnalysisPrompt.insightRequest(for: quake), kind: lastKind, userMessageID: userMessageID))
        } else {
            enqueue(.chat(question: question, kind: .chat, userMessageID: userMessageID))
        }
    }

    private func insightQuakeID(_ kind: Message.Kind) -> String? {
        if case .insight(let quakeID, _, _) = kind {
            return quakeID
        }
        return nil
    }

    /// 能否重新回答：最后一条是已经结束、由用户提问得到的回答。
    var canRegenerate: Bool {
        guard !isBusy, let last = messages.last, last.role == .assistant, !last.kind.isAutomatic else { return false }
        guard messages.count >= 2 else { return false }
        return messages[messages.count - 2].role == .user
    }

    // MARK: 主动服务

    /// 现在是否允许主动调用模型。
    var proactiveAllowed: Bool {
        guard defaults.bool(forKey: PrefKey.aiProactive) else { return false }
        let model = defaults.string(forKey: PrefKey.aiModel) ?? ""
        guard !model.isEmpty else { return false }
        // 这里只判断地址，不读取密钥。
        let config = AIConfig(baseURL: defaults.string(forKey: PrefKey.aiBaseURL) ?? PrefDefault.aiBaseURL,
                              model: model, apiKey: "")
        return config.isLocal || defaults.bool(forKey: PrefKey.aiProactiveRemote)
    }

    /// 是否该生成今天的自动简报：北京时间 7 点以后，并且今天还没有生成过。
    /// 7 点以前不生成，避免在凌晨生成一份几乎没有内容的“今日”简报。
    nonisolated static func shouldGenerateBriefing(now: Date, lastDay: String?) -> Bool {
        guard Fmt.beijingCalendar.component(.hour, from: now) >= 7 else { return false }
        return lastDay != Fmt.dayKey.string(from: now)
    }

    private func dataRefreshed() {
        guard proactiveAllowed, quakeStore?.lastUpdated != nil else { return }
        let now = Date()
        guard AssistantStore.shouldGenerateBriefing(now: now, lastDay: briefedDay) else { return }
        briefedDay = Fmt.dayKey.string(from: now)
        enqueue(.briefing(automatic: true))
    }

    private func alertRaised(for quake: Earthquake) {
        guard proactiveAllowed else { return }
        enqueue(.insight(quake))
    }

    // MARK: 对话历史

    /// 从已有的消息里取出最近几组“用户提问 + 模型回答”，用来让模型接着上文回答。
    /// 只取一问一答紧挨着、并且已经顺利完成的组，这样发给模型的角色一定是一问一答交替出现，
    /// 有些模型的对话模板不接受两条回答连在一起。
    nonisolated static func historyTurns(from messages: [Message], pairLimit: Int) -> [ChatTurn] {
        var pairs: [[ChatTurn]] = []
        var index = 0
        while index + 1 < messages.count {
            let question = messages[index]
            let answer = messages[index + 1]
            if question.role == .user, answer.role == .assistant, !answer.kind.isAutomatic,
               !answer.isStreaming, answer.errorText == nil, !answer.text.isEmpty {
                pairs.append([
                    ChatTurn(role: .user, content: question.text),
                    ChatTurn(role: .assistant, content: answer.text),
                ])
                index += 2
            } else {
                index += 1
            }
        }
        return pairs.suffix(pairLimit).flatMap { $0 }
    }

    // MARK: 执行

    /// 排队：用户自己要求的按先后顺序排在前面，主动服务的排在后面。
    private func enqueue(_ job: Job) {
        if job.isProactiveInsight {
            let waiting = queue.filter(\.isProactiveInsight).count
            if waiting >= AssistantStore.maxQueuedInsights,
               let oldest = queue.firstIndex(where: \.isProactiveInsight) {
                queue.remove(at: oldest)
            }
        }
        if job.isUserInitiated {
            let position = queue.firstIndex(where: { !$0.isUserInitiated }) ?? queue.count
            queue.insert(job, at: position)
        } else {
            queue.append(job)
        }
        runNext()
    }

    private func runNext() {
        guard !isBusy, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        isBusy = true

        let context = currentContext()
        var system = AnalysisPrompt.systemTurn(data: context.dataBlock)
        var turns: [ChatTurn] = []
        let kind: Message.Kind

        switch job {
        case .chat(let question, let messageKind, let userMessageID):
            // 只把这次提问之前的消息当作历史。
            let questionIndex = messages.firstIndex(where: { $0.id == userMessageID }) ?? messages.count
            let earlier = Array(messages[..<questionIndex])
            // 最近一条主动生成的内容也告诉模型，用户可能会接着问。
            if let recent = earlier.last(where: { $0.kind.isAutomatic && $0.errorText == nil && !$0.text.isEmpty }) {
                system.content += "\n\n你之前自动生成过下面这段内容，用户可能会问到它：\n" + recent.text
            }
            turns = AssistantStore.historyTurns(from: earlier, pairLimit: AssistantStore.historyPairs)
            turns.append(ChatTurn(role: .user, content: question))
            kind = messageKind
        case .briefing(let automatic):
            turns = [ChatTurn(role: .user, content: AnalysisPrompt.briefingRequest)]
            kind = .briefing(automatic: automatic)
        case .insight(let quake):
            turns = [ChatTurn(role: .user, content: AnalysisPrompt.insightRequest(for: quake))]
            kind = .insight(quakeID: quake.id, title: "\(Fmt.magnitude(quake.magnitude)) 级 · \(quake.place)", automatic: true)
        }
        turns.insert(system, at: 0)

        var answer = Message(role: .assistant, kind: kind)
        answer.scope = context.summary
        answer.isStreaming = true
        messages.append(answer)
        let answerID = answer.id

        task = Task { [weak self] in
            // 密钥只在真正发请求时读取一次。
            let config = AIConfig.current()
            do {
                for try await piece in AIClient.streamChat(config: config, turns: turns) {
                    if Task.isCancelled { return }
                    self?.append(piece, to: answerID)
                }
                if Task.isCancelled { return }
                self?.completed(answerID, error: nil)
            } catch {
                if Task.isCancelled { return }
                self?.completed(answerID, error: AIClient.describe(error, config: config))
            }
        }
    }

    private func append(_ piece: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].raw += piece
    }

    private func completed(_ id: UUID, error: String?) {
        task = nil
        if let index = messages.lastIndex(where: { $0.id == id }) {
            messages[index].isStreaming = false
            var problem = error
            if problem == nil && messages[index].text.isEmpty {
                problem = "模型只输出了思考过程，没有给出回答。可以换一个模型再试。"
            }
            messages[index].errorText = problem
            let message = messages[index]
            let automatic = message.kind.isAutomatic

            if problem == nil {
                if case .insight(let quakeID, let title, _) = message.kind {
                    insights[quakeID] = message.text
                    if automatic, defaults.bool(forKey: PrefKey.aiProactiveNotify) {
                        Notifier.shared.postInsight(title: "智能解读 · \(title)", body: message.text, quakeID: quakeID)
                    }
                }
                if automatic, !isVisible {
                    unread += 1
                }
            } else if automatic {
                // 主动服务失败时不打扰用户：把这条没有内容的消息撤掉。
                messages.remove(at: index)
            }
        }
        if messages.count > AssistantStore.maxMessages {
            messages.removeFirst(messages.count - AssistantStore.maxMessages)
        }
        isBusy = false
        runNext()
    }

    // MARK: 界面检查

    /// 自动构建时用来检查界面的样例对话（内容是虚构的示例），平时不会用到。
    func loadDemoConversation() {
        var briefing = Message(role: .assistant, kind: .briefing(automatic: true))
        briefing.scope = "今日 · 42 次地震 · 示例数据"
        briefing.raw = "（示例）今日共记录到 42 次地震，其中 4.0–4.9 级 29 次，5.0–5.9 级 11 次，6.0–6.9 级 2 次。\n最大的一次是 03:26:31 发生在示例地点的 **6.1 级**地震，震源深度 10 千米。\n国内记录到 5 次，最大为 4.2 级。\n这是震后速报，不是地震预警。"
        messages.append(briefing)
        messages.append(Message(role: .user, kind: .chat, raw: "各机构给的震级为什么不一样？"))
        var answer = Message(role: .assistant, kind: .chat)
        answer.scope = briefing.scope
        answer.raw = "不同机构使用的台站、计算方法和震级类型（例如 mb、Mw）不一样，所以同一次地震的震级常有零点几级的差别，这是正常现象。\n- 列表和地图用的是排在最前面的机构给出的参数；\n- 其他机构的结果可以在详情里对比。"
        messages.append(answer)
    }
}
