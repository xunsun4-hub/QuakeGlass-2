import SwiftUI
import Charts

/// 数据洞察：对当前列表里的地震做简单统计。
struct InsightsView: View {
    let quakes: [Earthquake]
    let rangeLabel: String
    let rangeSeconds: TimeInterval
    let sourceName: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let stats = QuakeStats(quakes: quakes, rangeSeconds: rangeSeconds)

        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                if quakes.isEmpty {
                    ContentUnavailableView(
                        "没有可统计的记录",
                        systemImage: "chart.bar.xaxis",
                        description: Text("当前的时间范围和震级筛选下没有地震记录。")
                    )
                    .padding(.vertical, 60)
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        summary(stats)
                        magnitudeSection(stats)
                        timeSection(stats)
                        depthSection(stats)
                        Text("统计只针对当前列表中的记录（\(sourceName)，\(rangeLabel)）。不同机构收录地震的震级下限和范围不同，次数多少不能直接说明地震活动的强弱。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(20)
                }
            }
        }
        .frame(width: 660, height: 640)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("数据洞察")
                    .font(.title2.weight(.semibold))
                Text("\(sourceName) · \(rangeLabel)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("完成") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func summary(_ stats: QuakeStats) -> some View {
        HStack(spacing: 12) {
            StatTile(title: "地震次数", value: "\(stats.total)", note: "当前列表")
            StatTile(
                title: "最大震级",
                value: stats.strongest.map { Fmt.magnitude($0.magnitude) } ?? "—",
                note: stats.strongest?.place ?? ""
            )
            StatTile(title: "5.0 级及以上", value: "\(stats.countAtLeastFive)", note: "次")
        }
    }

    private func magnitudeSection(_ stats: QuakeStats) -> some View {
        GroupBox("震级分布") {
            Chart(MagnitudeStyle.bands) { band in
                BarMark(
                    x: .value("震级", band.label),
                    y: .value("次数", stats.magnitudeCounts[band.id])
                )
                .foregroundStyle(MagnitudeStyle.color(band.sample))
                .annotation(position: .top) {
                    Text("\(stats.magnitudeCounts[band.id])")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 170)
            .padding(.top, 6)
        }
    }

    private func timeSection(_ stats: QuakeStats) -> some View {
        GroupBox(stats.timeIsHourly ? "每小时次数（北京时间）" : "每日次数（北京时间）") {
            // 横轴用数值（第 n 根柱子占据 n 到 n+1），这样可以只在少数位置标注文字，不会挤在一起。
            Chart(stats.timeBins) { bin in
                BarMark(
                    xStart: .value("开始", Double(bin.id) + 0.12),
                    xEnd: .value("结束", Double(bin.id) + 0.88),
                    yStart: .value("起点", 0),
                    yEnd: .value("次数", bin.count)
                )
                .foregroundStyle(Color.accentColor)
            }
            .chartXScale(domain: 0.0...Double(max(1, stats.timeBins.count)))
            .chartXAxis {
                AxisMarks(values: stats.timeTickPositions) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel {
                        Text(stats.timeLabel(at: value.as(Double.self) ?? -1))
                    }
                }
            }
            .frame(height: 150)
            .padding(.top, 6)
        }
    }

    private func depthSection(_ stats: QuakeStats) -> some View {
        GroupBox("震源深度分布（千米）") {
            Chart(stats.depthBins) { bin in
                BarMark(
                    x: .value("次数", bin.count),
                    y: .value("深度", bin.label)
                )
                .foregroundStyle(Color.accentColor.opacity(0.8))
                .annotation(position: .trailing) {
                    Text("\(bin.count)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: CGFloat(stats.depthBins.count) * 30 + 30)
            .padding(.top, 6)
        }
    }
}

/// 概览里的一个数字卡片。
struct StatTile: View {
    let title: String
    let value: String
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(note)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
