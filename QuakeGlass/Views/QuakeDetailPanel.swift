import SwiftUI

/// 悬浮在地图右上角的地震详情（Liquid Glass 面板）。
struct QuakeDetailPanel: View {
    let quake: Earthquake
    let home: HomeLocation?
    let onLocate: () -> Void
    let onAnalyze: () -> Void
    let onClose: () -> Void

    @Environment(AssistantStore.self) private var assistant

    /// 离震中最近的县级行政区（按内置地名库的中心点计算）。
    @State private var hintText: String?
    /// 按经纬度联网反查到的所在地。
    @State private var addressText: String?
    @State private var addressLoading = false

    var body: some View {
        // 窗口够高时按内容高度显示；不够高时改为可滚动。
        ViewThatFits(in: .vertical) {
            content
            ScrollView {
                content
            }
        }
        .glassPanel()
        .task(id: quake.id) {
            await loadLocationDetails()
        }
    }

    private func loadLocationDetails() async {
        hintText = nil
        addressText = nil
        addressLoading = true
        let latitude = quake.latitude
        let longitude = quake.longitude

        let hint = await PlaceDirectory.shared.hint(latitude: latitude, longitude: longitude)
        if Task.isCancelled { return }
        hintText = hint?.text

        let address = await ReverseGeocoder.address(latitude: latitude, longitude: longitude)
        if Task.isCancelled { return }
        addressText = address
        addressLoading = false
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let home {
                RouteStrip(
                    fromName: home.name,
                    toName: quake.place,
                    distanceKm: Geo.distanceKm(from: home.coordinate, to: quake.coordinate)
                )
            }
            Divider().opacity(0.5)
            parameterRows
            if !quake.alternates.isEmpty {
                agencyComparison
            }
            locationRows
            // 解读按地震编号保存；合并后主记录换了机构时，用其他机构的编号也能找到。
            if let insight = quake.allSolutions.lazy.compactMap({ assistant.insights[$0.id] }).first {
                insightCard(insight)
            }
            Divider().opacity(0.5)
            actions
            footnote
        }
        .padding(16)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            MagnitudeBadge(magnitude: quake.magnitude, size: 56)

            VStack(alignment: .leading, spacing: 4) {
                Text(quake.place)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text(headerSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .help("关闭详情")
            .accessibilityLabel("关闭详情")
        }
    }

    private var headerSubtitle: String {
        var parts = [Fmt.relative(quake.time)]
        if let status = quake.status.label { parts.append(status) }
        if let type = quake.nonNaturalType { parts.append(type) }
        return parts.joined(separator: " · ")
    }

    /// 数据来源直接给出的参数。
    private var parameterRows: some View {
        VStack(alignment: .leading, spacing: 9) {
            InfoRow(label: "发震时刻", value: "\(Fmt.dayText.string(from: quake.time))\n\(Fmt.secondsClock.string(from: quake.time)) 北京时间")
            InfoRow(label: "震中经纬度", value: "\(Fmt.latitude(quake.latitude))\n\(Fmt.longitude(quake.longitude))")
            InfoRow(label: "震源深度", value: Fmt.depth(quake.depthKm))
            if let type = quake.magnitudeType, !type.isEmpty {
                InfoRow(label: "震级类型", value: type)
            }
            if let eventType = quake.eventType, !eventType.isEmpty {
                InfoRow(label: "事件类型", value: eventType)
            }
            if let original = quake.originalPlace {
                InfoRow(label: "来源原文", value: original)
            }
            InfoRow(label: "数据来源", value: quake.source.fullName)
        }
    }

    /// 各机构对同一次地震的测定结果。第一行是主记录（上面各项参数用的就是它）。
    private var agencyComparison: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("各机构测定结果")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let spread = quake.magnitudeSpread {
                    Text("震级 \(Fmt.magnitude(spread.lowerBound))–\(Fmt.magnitude(spread.upperBound))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                ForEach(quake.allSolutions) { solution in
                    GridRow {
                        Text(solution.source.shortName)
                            .fontWeight(solution.id == quake.id ? .semibold : .regular)
                        Text("\(Fmt.magnitude(solution.magnitude))\(solution.magnitudeType.map { " \($0)" } ?? "")")
                            .monospacedDigit()
                        Text(solution.depthKm == nil ? "深度未提供" : "深 \(Fmt.depth(solution.depthKm))")
                            .monospacedDigit()
                        Text(Fmt.secondsClock.string(from: solution.time))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
            .font(.caption)
            Text("各机构使用的台站、方法和震级类型不同，结果略有出入是正常的。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// 模型对这次地震的解读（主动服务生成，或用户点“智能解读”后生成）。
    private func insightCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("智能解读（模型生成，可能有误）", systemImage: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// 由本应用根据经纬度计算或查询出来的内容。
    private var locationRows: some View {
        VStack(alignment: .leading, spacing: 9) {
            InfoRow(label: "所在地", value: addressValue)
            if let hintText {
                InfoRow(label: "参考位置", value: hintText)
            }
            InfoRow(label: "能量估算", value: energyText)
            if quake.tsunamiFlag {
                InfoRow(
                    label: "海啸标记",
                    value: "USGS 为大洋区域的较大地震设置此标记，它不表示已经发生或将要发生海啸"
                )
            }
        }
    }

    private var addressValue: String {
        if let addressText, !addressText.isEmpty { return addressText }
        return addressLoading ? "查询中…" : "未查到（可能位于海域、无人区，或网络不可用）"
    }

    private var energyText: String {
        let joules = Geo.energyJoules(magnitude: quake.magnitude)
        return "约 \(Fmt.energy(joules))\n相当于约 \(Fmt.tntEquivalent(joules)) TNT"
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(action: onLocate) {
                Label("定位", systemImage: "scope")
            }
            .buttonStyle(.borderedProminent)

            Button(action: onAnalyze) {
                Label("智能解读", systemImage: "sparkles")
            }
            .buttonStyle(.bordered)

            if let url = quake.detailURL {
                Link(destination: url) {
                    Label("来源", systemImage: "safari")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var footnote: some View {
        Text("震级、位置等参数以数据来源机构发布的为准，自动测定的结果可能在正式测定后修正；震中定位本身通常有几千米甚至更大的误差。“所在地”是按震中经纬度联网查询的结果，“参考位置”是与最近的县级行政区中心点（或海外城市）的相对位置，震中不一定在该行政区境内。能量按 lg E = 1.5M + 4.8（E 以焦耳计）估算，只供了解量级。")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// “我的位置 → 震中”的航线条：两端是地点，中间是距离。
struct RouteStrip: View {
    let fromName: String
    let toName: String
    let distanceKm: Double

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("我的位置")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(fromName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 3) {
                Text(Fmt.roundedDistance(distanceKm))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .fixedSize()
                HStack(spacing: 3) {
                    Image(systemName: "house.fill")
                        .font(.system(size: 8))
                    DashedLine()
                        .frame(width: 54, height: 1)
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 9))
                }
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .trailing, spacing: 2) {
                Text("震中")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(toName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 一条水平虚线。
struct DashedLine: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: 0, y: proxy.size.height / 2))
                path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height / 2))
            }
            .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [4, 3]))
        }
    }
}
