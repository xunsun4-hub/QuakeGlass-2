import SwiftUI

/// 智能分析的对话窗口：气泡式的多轮对话，回答逐段出现；主动服务生成的简报和解读也显示在这里。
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

    private var isLocal: Bool {
        AIConfig(baseURL: baseURL, model: model, apiKey: "").isLocal
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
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
        }
        .frame(minWidth: 720, idealWidth: 780, maxWidth: 960, minHeight: 580, idealHeight: 680, maxHeight: 900)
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
                    .help(context.summary)
            }

            Spacer(minLength: 12)

            modelBadge

            Menu {
                Button("新对话", systemImage: "square.and.pencil") {
                    assistant.clear()
                }
                Button("按当前列表生成简报", systemImage: "newspaper") {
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
            .menuStyle(.button)
            .buttonStyle(.borderless)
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
                .truncationMode(.middle)
            Text(isLocal ? "本机" : "远程")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: 240)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .help(isLocal ? "模型在这台电脑上运行，数据不会离开本机。" : "数据会发送到你在设置里填写的接口。")
    }

    // MARK: 对话

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if assistant.messages.isEmpty {
                        emptyState
                    }
                    ForEach(assistant.messages) { message in
                        MessageRow(message: message, isLast: message.id == assistant.messages.last?.id)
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
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 6)
                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: assistant.messages.count)
            }
            .defaultScrollAnchor(.bottom)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composer
            }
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
            AssistantAvatar(size: 60)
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
        .padding(.top, 56)
        .padding(.bottom, 20)
    }

    // MARK: 输入

    private var composer: some View {
        VStack(spacing: 10) {
            // 一行放得下几个问题就显示几个，不出现滚动条。
            ViewThatFits(in: .horizontal) {
                suggestionRow(count: suggestions.count)
                suggestionRow(count: 4)
                suggestionRow(count: 3)
                suggestionRow(count: 2)
                suggestionRow(count: 1)
            }
            .padding(.horizontal, 18)

            inputField

            Text("回答由语言模型生成，可能有误；地震参数请以发布机构为准。本应用提供的是震后速报，不是地震预警。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
        }
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background {
            // 上沿渐隐：滚到下面的消息会慢慢淡出，而不是被一条直线切断。
            let base = Color(nsColor: .windowBackgroundColor)
            LinearGradient(
                stops: [
                    Gradient.Stop(color: base.opacity(0), location: 0),
                    Gradient.Stop(color: base.opacity(0.94), location: 0.22),
                    Gradient.Stop(color: base, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func suggestionRow(count: Int) -> some View {
        HStack(spacing: 8) {
            ForEach(suggestions.prefix(count), id: \.self) { suggestion in
                Button(suggestion) {
                    assistant.send(suggestion)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .fixedSize()
                .disabled(model.isEmpty || assistant.isBusy)
            }
        }
    }

    private var inputField: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("问点什么…（回车发送）", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .font(.body)
                .focused($inputFocused)
                .onSubmit(submit)
                .padding(.vertical, 7)

            sendButton
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(inputFocused ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
        }
        .padding(.horizontal, 18)
        .animation(.easeOut(duration: 0.15), value: inputFocused)
    }

    private var sendButton: some View {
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
        .tint(assistant.isBusy ? Color.red : Color.accentColor)
        .disabled(!assistant.isBusy && (model.isEmpty || trimmedDraft.isEmpty))
        .help(assistant.isBusy ? "停止" : "发送")
    }

    private func submit() {
        let text = trimmedDraft
        guard !text.isEmpty, !model.isEmpty, !assistant.isBusy else { return }
        draft = ""
        assistant.send(text)
    }
}

// MARK: - 一条消息

private struct MessageRow: View {
    @Environment(AssistantStore.self) private var assistant

    let message: AssistantStore.Message
    /// 是不是对话里的最后一条（只有最后一条显示“重新回答”）。
    let isLast: Bool

    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        switch message.role {
        case .user:
            userBubble
        case .assistant:
            assistantBubble
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 100)
            Text(message.text)
                .textSelection(.enabled)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.82)],
                                   startPoint: .top, endPoint: .bottom),
                    in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18,
                                               bottomTrailingRadius: 6, topTrailingRadius: 18, style: .continuous)
                )
        }
    }

    private var assistantBubble: some View {
        HStack(alignment: .top, spacing: 10) {
            AssistantAvatar(size: 28)
            VStack(alignment: .leading, spacing: 8) {
                if let kindTitle {
                    Label(kindTitle, systemImage: kindSymbol)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                content
                footer
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                Color.primary.opacity(0.055),
                in: UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 18,
                                           bottomTrailingRadius: 18, topTrailingRadius: 18, style: .continuous)
            )
            Spacer(minLength: 60)
        }
        .onHover { hovering = $0 }
    }

    /// 简报和解读带一行小标题，说明它的来历和依据的数据范围。
    private var kindTitle: String? {
        switch message.kind {
        case .chat:
            return nil
        case .briefing(let automatic):
            let head = automatic ? "简报 · 自动生成" : "简报"
            return message.scope.map { "\(head) · \($0)" } ?? head
        case .insight(_, let title, let automatic):
            return automatic ? "新地震解读 · \(title)" : "解读 · \(title)"
        }
    }

    private var kindSymbol: String {
        switch message.kind {
        case .chat: return "sparkles"
        case .briefing: return "newspaper"
        case .insight: return "waveform.path.ecg"
        }
    }

    @ViewBuilder
    private var content: some View {
        if message.isThinking {
            ThinkingIndicator()
        } else if !message.text.isEmpty {
            Text(ChatText.attributed(message.text))
                .textSelection(.enabled)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let errorText = message.errorText {
            Label(errorText, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if message.isStreaming {
                Text(message.isThinking ? "正在思考…" : "正在回答…")
            } else {
                Text(Fmt.clock.string(from: message.date))
            }

            if !message.isStreaming && !message.text.isEmpty {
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
            }

            if isLast && assistant.canRegenerate {
                Button {
                    assistant.regenerate()
                } label: {
                    Label(message.errorText == nil ? "重新回答" : "重试", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .opacity(hovering || message.errorText != nil ? 1 : 0)
            }
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .labelStyle(.titleAndIcon)
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - 小部件

/// 助手的头像：一个带渐变的圆形图标。
struct AssistantAvatar: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(Color.white)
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
                    let wave = max(0.0, sin(phase * 5.0 - Double(index) * 0.9))
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 7, height: 7)
                        .opacity(0.35 + 0.65 * wave)
                        .offset(y: -3.0 * wave)
                }
            }
            .frame(height: 16)
        }
        .accessibilityLabel("正在思考")
    }
}

/// 主窗口上的提示：主动服务生成了新的简报或解读，点一下打开对话窗口。
struct AssistantChip: View {
    let message: AssistantStore.Message
    let count: Int
    let onOpen: () -> Void

    private var title: String {
        let head: String
        switch message.kind {
        case .insight(_, let title, _):
            head = "新地震解读 · \(title)"
        case .briefing:
            head = "智能简报已生成"
        case .chat:
            head = "智能分析有新回答"
        }
        return count > 1 ? "\(head)（共 \(count) 条新内容）" : head
    }

    private var preview: String {
        let firstLine = message.text.split(separator: "\n").first.map(String.init) ?? ""
        return ChatText.displayMarkdown(firstLine).replacingOccurrences(of: "**", with: "")
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                AssistantAvatar(size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .frame(maxWidth: 440, alignment: .leading)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .help("打开智能分析")
    }
}
