import SwiftUI

/// 智能分析的对话窗口：气泡式的多轮对话，回答逐字出现；主动服务生成的简报和解读也显示在这里。
struct AssistantView: View {
    @Environment(AssistantStore.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    /// 打开窗口时要请模型解读的地震（从详情面板点“智能解读”进来时才有）。
    let focus: Earthquake?

    @AppStorage(PrefKey.aiBaseURL) private var baseURL: String = PrefDefault.aiBaseURL
    @AppStorage(PrefKey.aiModel) private var model: String = PrefDefault.aiModel
    @AppStorage(PrefKey.aiIncludeDistance) private var includeDistance: Bool = PrefDefault.aiIncludeDistance
    @AppStorage(PrefKey.aiProactive) private var proactive: Bool = PrefDefault.aiProactive

    @State private var draft = ""
    @State private var didHandleFocus = false
    @FocusState private var inputFocused: Bool

    private static let bottomAnchor = "assistant.bottom"

    private var config: AIConfig {
        AIConfig(baseURL: baseURL, model: model, apiKey: "")
    }

    private let suggestions = [
        "今天有哪些值得注意的地震？",
        "国内今天的情况怎样？",
        "离我最近的一次有多远？",
        "各机构给的震级为什么不一样？",
        "震级和震源深度分别是什么意思？",
    ]

    var body: some View {
        let context = assistant.currentContext()

        VStack(spacing: 0) {
            header(context: context)
            Divider()
            conversation
            composer
        }
        .frame(minWidth: 720, idealWidth: 780, maxWidth: 960, minHeight: 600, idealHeight: 700, maxHeight: 900)
        .onAppear {
            assistant.isVisible = true
            inputFocused = true
            if let focus, !didHandleFocus {
                didHandleFocus = true
                assistant.explain(focus)
            }
        }
        .onDisappear {
            assistant.isVisible = false
        }
    }

    // MARK: 顶部

    private func header(context: AnalysisContext) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AssistantAvatar(size: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text("智能分析")
                    .font(.title3.weight(.semibold))
                Text(context.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 12)

            modelBadge

            Menu {
                Button("新对话", systemImage: "square.and.pencil") {
                    assistant.clear()
                }
                Button("生成简报", systemImage: "newspaper") {
                    assistant.requestBriefing()
                }
                .disabled(model.isEmpty)
                Button("重新回答", systemImage: "arrow.clockwise") {
                    assistant.regenerate()
                }
                .disabled(!assistant.canRegenerate)
                Divider()
                Toggle("把离我的距离一并提供给模型", isOn: $includeDistance)
                Toggle("主动服务（自动简报与新地震解读）", isOn: $proactive)
                Divider()
                Button("模型设置…", systemImage: "gearshape") {
                    openSettings()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")

            Button("完成") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    /// 当前用的是哪个模型、在不在本机。
    private var modelBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.isEmpty ? Color.orange : Color.green)
                .frame(width: 7, height: 7)
            Text(model.isEmpty ? "未选择模型" : model)
                .lineLimit(1)
            Text(config.isLocal ? "本机" : "远程")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .help(config.isLocal ? "模型在这台电脑上运行，数据不会离开本机。" : "数据会发送到你在设置里填写的接口。")
    }

    // MARK: 对话

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if assistant.messages.isEmpty {
                        emptyState
                    }
                    ForEach(assistant.messages) { message in
                        MessageRow(message: message)
                            .id(message.id)
                            .transition(.asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .opacity
                            ))
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(AssistantView.bottomAnchor)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: assistant.messages.count)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: assistant.messages.count) {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(AssistantView.bottomAnchor, anchor: .bottom)
                }
            }
            .onChange(of: assistant.messages.last?.raw.count) {
                proxy.scrollTo(AssistantView.bottomAnchor, anchor: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            AssistantAvatar(size: 56)
            Text(model.isEmpty ? "先选一个模型" : "想了解什么？")
                .font(.title2.weight(.semibold))
            if model.isEmpty {
                Text("还没有选择模型。本机装了 Ollama 的话，到设置里点“使用本机 Ollama”就可以开始。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("打开模型设置…") {
                    openSettings()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Text("我会依据当前列表里的地震数据回答，不做地震预测。\n可以直接提问，也可以点下面的问题。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .padding(.bottom, 20)
    }

    // MARK: 输入

    private var composer: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            assistant.send(suggestion)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(model.isEmpty || assistant.isBusy)
                    }
                }
                .padding(.horizontal, 18)
            }
            .scrollIndicators(.hidden)

            HStack(alignment: .bottom, spacing: 10) {
                TextField("问点什么…（回车发送）", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .font(.body)
                    .focused($inputFocused)
                    .onSubmit(submit)
                    .padding(.vertical, 6)

                Button {
                    if assistant.isBusy {
                        assistant.stop()
                    } else {
                        submit()
                    }
                } label: {
                    Image(systemName: assistant.isBusy ? "stop.fill" : "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 18, height: 18)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .tint(assistant.isBusy ? .red : .accentColor)
                .disabled(!assistant.isBusy && (model.isEmpty || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                .help(assistant.isBusy ? "停止" : "发送")
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(inputFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .padding(.horizontal, 18)
            .animation(.easeOut(duration: 0.15), value: inputFocused)

            Text("回答由语言模型生成，可能有误；地震参数请以发布机构为准。本应用提供的是震后速报，不是地震预警。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
        }
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.isEmpty, !assistant.isBusy else { return }
        draft = ""
        assistant.send(text)
    }
}

// MARK: - 一条消息

private struct MessageRow: View {
    let message: AssistantStore.Message
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 90)
                Text(message.text)
                    .textSelection(.enabled)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.82)],
                                       startPoint: .top, endPoint: .bottom),
                        in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18,
                                                   bottomTrailingRadius: 6, topTrailingRadius: 18, style: .continuous)
                    )
            }
        case .assistant:
            HStack(alignment: .top, spacing: 10) {
                AssistantAvatar(size: 28)
                VStack(alignment: .leading, spacing: 8) {
                    kindLabel
                    content
                    footer
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(
                    .quaternary.opacity(0.55),
                    in: UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 18,
                                               bottomTrailingRadius: 18, topTrailingRadius: 18, style: .continuous)
                )
                Spacer(minLength: 60)
            }
            .onHover { hovering = $0 }
        }
    }

    /// 主动服务生成的消息带一个小标签，说明它的来历。
    @ViewBuilder
    private var kindLabel: some View {
        switch message.kind {
        case .chat:
            EmptyView()
        case .briefing:
            Label("今日简报 · 自动生成", systemImage: "newspaper")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        case .insight(_, let title, let automatic):
            Label(automatic ? "新地震解读 · \(title)" : "解读 · \(title)", systemImage: "waveform.path.ecg")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var content: some View {
        if message.isThinking {
            ThinkingIndicator()
        } else if !message.text.isEmpty {
            Text(MessageRow.attributed(message.text))
                .textSelection(.enabled)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let errorText = message.errorText {
            Label(errorText, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if message.isStreaming {
                Text(message.isThinking ? "正在思考…" : "正在回答…")
            } else {
                Text(Fmt.clock.string(from: message.date))
            }
            if !message.isStreaming, !message.text.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.plain)
                .opacity(hovering || copied ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: hovering)
            }
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }

    /// 把回答里的行内 Markdown（加粗、行内代码等）转成带样式的文字；换行和列表符号原样保留。
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: - 小部件

/// 助手的头像：一个带渐变的圆形图标。
struct AssistantAvatar: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [Color(red: 0.16, green: 0.50, blue: 0.96), Color(red: 0.05, green: 0.66, blue: 0.70)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: Circle()
            )
    }
}

/// 模型还没开始输出时显示的三个跳动的小圆点。
private struct ThinkingIndicator: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = sin(phase * 5.0 - Double(index) * 0.9)
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 7, height: 7)
                        .opacity(0.35 + 0.65 * max(0, wave))
                        .offset(y: -3 * max(0, wave))
                }
            }
            .frame(height: 16)
        }
        .accessibilityLabel("正在思考")
    }
}
