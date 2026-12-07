import Foundation
import Observation

/// 交给模型的数据范围：当前列表里的地震，以及相关说明。
struct AnalysisContext {
    var quakes: [Earthquake]
    var rangeLabel: String
    var sourceName: String
    var home: HomeLocation?
    var includeDistance: Bool

    /// 界面上用的一句话说明，例如“今日 · 42 次地震 · 中国地震台网、USGS”。
    var summary: String {
        "\(rangeLabel) · \(quakes.count) 次地震 · \(sourceName)"
    }

    var dataBlock: String {
        AnalysisPrompt.dataBlock(quakes: quakes, rangeLabel: rangeLabel, sourceName: sourceName,
                                 home: home, includeDistance: includeDistance)
    }
}

/// 智能分析的状态：对话内容、正在进行的回答，以及“主动服务”。
///
/// 主动服务指两件事，都由本应用自己发起、不需要用户提问：
/// 1. 每天第一次取到数据后，生成一份当日简报；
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
            /// 自动生成的当日简报。
            case briefing
            /// 对某一次地震的解读；automatic 表示是主动服务生成的。
            case insight(quakeID: String, title: String, automatic: Bool)
        }

        let id = UUID()
        var role: Role
        var kind: Kind
        /// 模型输出的原文（可能含思考过程标记）。
        var raw = ""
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
        case chat(question: String, kind: Message.Kind)
        case briefing
        case insight(Earthquake)
    }

    private(set) var messages: [Message] = []
    private(set) var isBusy = false
    /// 用户还没看过的主动消息条数。
    private(set) var unread = 0
    /// 各次地震的解读（地震编号 → 文字），供详情面板显示。
    private(set) var insights: [String: String] = [:]

    /// 对话窗口是否正开着。
    var isVisible = false {
        didSet {
            if isVisible { unread = 0 }
        }
    }

    @ObservationIgnored private weak var quakeStore: QuakeStore?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var queue: [Job] = []
    /// 已经生成过简报的日期（北京时间）。
    @ObservationIgnored private var briefedDay: String?
    private let defaults: UserDefaults

    /// 每次请求里最多带上多少条之前的对话。
    private static let historyLimit = 6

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
        var sourceName = SourceSelection.summary(sources)
        if sources.count > 1 {
            sourceName += "（同一次地震已合并，参数取自排在最前面的机构）"
        }
        return AnalysisContext(
            quakes: all.filter { $0.time >= cutoff && $0.magnitude >= minimum },
            rangeLabel: range.label,
            sourceName: sourceName,
            home: HomeLocation.current(from: defaults),
            includeDistance: defaults.bool(forKey: PrefKey.aiIncludeDistance)
        )
    }

    // MARK: 用户操作

    /// 提问。
    func send(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        messages.append(Message(role: .user, kind: .chat, raw: trimmed))
        enqueue(.chat(question: trimmed, kind: .chat), first: true)
    }

    /// 请模型解读某一次地震（用户在详情里点了“智能解读”）。
    func explain(_ quake: Earthquake) {
        let title = "\(Fmt.magnitude(quake.magnitude)) 级 · \(quake.place)"
        messages.append(Message(role: .user, kind: .chat, raw: "请解读这次地震：\(title)"))
        enqueue(.chat(question: AnalysisPrompt.insightRequest(for: quake),
                      kind: .insight(quakeID: quake.id, title: title, automatic: false)), first: true)
    }

    /// 立即生成一份简报（用户主动要求）。
    func requestBriefing() {
        enqueue(.briefing, first: true)
    }

    /// 停止正在进行的回答。
    func stop() {
        task?.cancel()
        task = nil
        finishStreaming(error: nil)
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
        guard !isBusy, let index = messages.lastIndex(where: { $0.role == .user }) else { return }
        let question = messages[index].raw
        messages.removeSubrange((index + 1)...)
        enqueue(.chat(question: question, kind: .chat), first: true)
    }

    /// 能否重新回答：最后一条是已经结束的回答，并且前面有用户的问题。
    var canRegenerate: Bool {
        guard !isBusy, let last = messages.last, last.role == .assistant, case .chat = last.kind else { return false }
        return messages.contains { $0.role == .user }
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

    private func dataRefreshed() {
        guard proactiveAllowed, quakeStore?.lastUpdated != nil else { return }
        let today = Fmt.dayKey.string(from: Date())
        guard briefedDay != today else { return }
        briefedDay = today
        enqueue(.briefing, first: false)
    }

    private func alertRaised(for quake: Earthquake) {
        guard proactiveAllowed else { return }
        enqueue(.insight(quake), first: false)
    }

    // MARK: 执行

    private func enqueue(_ job: Job, first: Bool) {
        if first {
            queue.insert(job, at: 0)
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
        var turns = [AnalysisPrompt.systemTurn(data: context.dataBlock)]
        let kind: Message.Kind
        let automatic: Bool
        switch job {
        case .chat(let question, let messageKind):
            // 带上最近几条已经完成的对话，让模型能接着上文回答。
            let finished = messages.dropLast().filter { !$0.isStreaming && $0.errorText == nil && !$0.text.isEmpty }
            for message in finished.suffix(AssistantStore.historyLimit) {
                turns.append(ChatTurn(role: message.role == .user ? .user : .assistant, content: message.text))
            }
            turns.append(ChatTurn(role: .user, content: question))
            kind = messageKind
            automatic = false
        case .briefing:
            turns.append(ChatTurn(role: .user, content: AnalysisPrompt.briefingRequest))
            kind = .briefing
            automatic = true
        case .insight(let quake):
            turns.append(ChatTurn(role: .user, content: AnalysisPrompt.insightRequest(for: quake)))
            kind = .insight(quakeID: quake.id, title: "\(Fmt.magnitude(quake.magnitude)) 级 · \(quake.place)", automatic: true)
            automatic = true
        }

        var answer = Message(role: .assistant, kind: kind)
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
                self?.completed(answerID, automatic: automatic, error: nil)
            } catch {
                if Task.isCancelled { return }
                self?.completed(answerID, automatic: automatic, error: AIClient.describe(error, config: config))
            }
        }
    }

    private func append(_ piece: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].raw += piece
    }

    private func completed(_ id: UUID, automatic: Bool, error: String?) {
        task = nil
        if let index = messages.lastIndex(where: { $0.id == id }) {
            messages[index].isStreaming = false
            messages[index].errorText = error
            let message = messages[index]
            if error == nil, !message.text.isEmpty {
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
        isBusy = false
        runNext()
    }

    private func finishStreaming(error: String?) {
        guard let index = messages.lastIndex(where: { $0.isStreaming }) else { return }
        messages[index].isStreaming = false
        messages[index].errorText = error
        if messages[index].text.isEmpty && error == nil {
            messages.remove(at: index)
        }
    }

    // MARK: 界面检查

    /// 自动构建时用来检查界面的样例对话，平时不会用到。
    func loadDemoConversation() {
        var briefing = Message(role: .assistant, kind: .briefing)
        briefing.raw = "今日共记录到 42 次地震，其中 4.0–4.9 级 29 次，5.0–5.9 级 11 次，6.0–6.9 级 2 次。\n最大的一次是 03:26:31 发生在示例地点的 **6.1 级**地震，震源深度 10 千米。\n国内记录到 5 次，最大为 4.2 级。\n这是震后速报，不是地震预警。"
        messages.append(briefing)
        messages.append(Message(role: .user, kind: .chat, raw: "各机构给的震级为什么不一样？"))
        var answer = Message(role: .assistant, kind: .chat)
        answer.raw = "不同机构使用的台站、计算方法和震级类型（例如 mb、Mw）不一样，所以同一次地震的震级常常相差 0.1 到 0.3，这是正常现象。\n- 列表里取的是排在最前面的机构的参数；\n- 其他机构的结果可以在详情面板里对比。"
        messages.append(answer)
    }
}
