import SwiftUI

/// 智能分析：把当前列表里的地震数据交给模型（本机 Ollama 或你配置的接口），请它解读和归纳。
struct AnalysisView: View {
    /// 当前列表里的地震（已按时间范围和震级筛选）。
    let quakes: [Earthquake]
    /// 从详情面板进来时，要重点解读的那一次地震。
    let focus: Earthquake?
    let rangeLabel: String
    let sourceName: String
    let home: HomeLocation?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    @AppStorage(PrefKey.aiBaseURL) private var baseURL: String = PrefDefault.aiBaseURL
    @AppStorage(PrefKey.aiModel) private var model: String = PrefDefault.aiModel
    @AppStorage(PrefKey.aiIncludeDistance) private var includeDistance: Bool = PrefDefault.aiIncludeDistance

    @State private var question = ""
    @State private var rawAnswer = ""
    @State private var isRunning = false
    @State private var errorText: String?
    @State private var askedQuestion: String?
    @State private var runTask: Task<Void, Never>?
    /// 从钥匙串读出的 API Key；只在窗口出现时读一次。
    @State private var apiKey = ""

    private var config: AIConfig {
        AIConfig(baseURL: baseURL, model: model, apiKey: apiKey)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            presets
            Divider()
            answerArea
            Divider()
            inputBar
        }
        .frame(width: 660, height: 660)
        .onAppear {
            apiKey = KeychainStore.readAPIKey()
        }
        .onDisappear {
            runTask?.cancel()
        }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("智能分析")
                    .font(.title2.weight(.semibold))
                Text("\(config.summary) · \(config.isLocal ? "本机运行，数据不离开这台电脑" : "数据会发送到你配置的接口")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("模型设置…") {
                openSettings()
            }
            Button("完成") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var presets: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let focus {
                    presetButton("解读这次地震", question: focusQuestion(focus))
                }
                presetButton("总结\(rangeLabel)的地震", question: "请概括这段时间的地震活动：一共多少次、最大的是哪一次、主要发生在哪些地区，并指出其中 5.0 级及以上的地震。")
                presetButton("按地区归纳", question: "请按地区归纳这些地震：每个地区各有几次、最大震级是多少。")
                presetButton("震源深度有什么特点", question: "这些地震的震源深度分布有什么特点？请解释浅源地震和深源地震对地面影响的一般差别，但不要推断数据里没有的灾情。")
                presetButton("名词解释", question: "请结合这些数据，解释“震级”“震源深度”“自动测定”和“正式测定”分别是什么意思。")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .disabled(isRunning)
    }

    private func presetButton(_ title: String, question: String) -> some View {
        Button(title) {
            ask(question)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func focusQuestion(_ quake: Earthquake) -> String {
        "请重点解读其中这一次地震：\(Fmt.fullTime.string(from: quake.time))，\(quake.place)，\(Fmt.magnitude(quake.magnitude)) 级，震源深度 \(Fmt.depth(quake.depthKm))。说明这些参数各自的含义，以及它在这段时间的地震里处于什么水平。"
    }

    // MARK: 回答

    private var answerArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let askedQuestion {
                    Text(askedQuestion)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }

                let visible = AnalysisPrompt.visibleText(from: rawAnswer)
                if !visible.isEmpty {
                    Text(Self.rendered(visible))
                        .font(.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if isRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("模型正在思考…")
                            .foregroundStyle(.secondary)
                    }
                } else if askedQuestion == nil {
                    introduction
                }
            }
            .padding(18)
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("点上面的按钮，或在下面输入问题，模型会根据当前列表里的 \(quakes.count) 条地震记录作答。")
            Text("注意：回答由语言模型生成，可能出现错误，不是地震部门的官方信息；模型不能预测地震，也不能用于地震预警。涉及安全的判断请以官方发布为准。")
                .foregroundStyle(.secondary)
            if model.isEmpty {
                Label("还没有选择模型。请点右上角“模型设置…”，在“智能分析”里选择一个模型。", systemImage: "info.circle")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
    }

    /// 把回答里的行内 Markdown（加粗等）渲染出来；解析失败就按纯文本显示。
    private static func rendered(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: text, options: options) {
            return attributed
        }
        return AttributedString(text)
    }

    // MARK: 输入

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("输入你想问的问题", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitQuestion()
                    }
                    .disabled(isRunning)

                if isRunning {
                    Button("停止") {
                        runTask?.cancel()
                    }
                } else {
                    Button("发送") {
                        submitQuestion()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            HStack(spacing: 10) {
                if home != nil {
                    Toggle("把各次地震到“我的位置”的距离也告诉模型", isOn: $includeDistance)
                        .toggleStyle(.checkbox)
                        .help("开启后，模型可以回答“离我多远”之类的问题。接口不在本机时，对方有可能据此推算出你的大致位置。")
                }
                Spacer()
                Text("模型生成，可能有误")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func submitQuestion() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        question = ""
        ask(text)
    }

    private func ask(_ text: String) {
        guard !isRunning else { return }
        askedQuestion = text
        rawAnswer = ""
        errorText = nil
        isRunning = true

        let currentConfig = config
        let data = AnalysisPrompt.dataBlock(
            quakes: quakes,
            rangeLabel: rangeLabel,
            sourceName: sourceName,
            home: home,
            includeDistance: includeDistance
        )
        let message = AnalysisPrompt.userMessage(question: text, data: data)

        runTask = Task {
            do {
                for try await piece in AIClient.streamChat(config: currentConfig, system: AnalysisPrompt.system, user: message) {
                    rawAnswer += piece
                }
            } catch {
                if !Task.isCancelled {
                    errorText = AIClient.describe(error, config: currentConfig)
                }
            }
            isRunning = false
        }
    }
}
