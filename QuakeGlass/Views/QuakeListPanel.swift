import SwiftUI

/// 悬浮在地图左侧的地震列表（Liquid Glass 面板）。
struct QuakeListPanel: View {
    /// 已按时间范围和震级筛选过的地震，按时间从新到旧。
    let quakes: [Earthquake]
    let selectedID: String?
    let home: HomeLocation?
    let rangeLabel: String
    @Binding var mode: ListMode
    let onPick: (Earthquake) -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.5)
            if quakes.isEmpty {
                emptyState
            } else {
                list
            }
            Divider().opacity(0.5)
            footer
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .glassPanel()
    }

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("地震速报")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text(rangeLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            summary
            Picker("排列方式", selection: $mode) {
                ForEach(ListMode.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            MagnitudeLegend()
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    /// 各项数据：次数、最大震级、5 级以上次数、最近一次的时间。
    private var summary: some View {
        let strongest = quakes.max { $0.magnitude < $1.magnitude }
        let atLeastFive = quakes.filter { $0.magnitude >= 5.0 }.count
        return HStack(spacing: 8) {
            SummaryCell(title: "次数", value: "\(quakes.count)")
            SummaryCell(title: "最大震级", value: strongest.map { Fmt.magnitude($0.magnitude) } ?? "—")
            SummaryCell(title: "5.0 级及以上", value: "\(atLeastFive)")
            SummaryCell(title: "最近一次", value: quakes.first.map { Fmt.clock.string(from: $0.time) } ?? "—")
        }
        .animation(.default, value: quakes.count)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "暂无地震记录",
            systemImage: "waveform.path.ecg",
            description: Text("当前的时间范围和震级筛选下没有记录。")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 列表

    private var list: some View {
        // 每分钟重绘一次，让“5 分钟前”这类相对时间保持准确。
        TimelineView(.everyMinute) { context in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        switch mode {
                        case .time:
                            rows(for: quakes, now: context.date)
                        case .magnitude:
                            rows(for: sortedByMagnitude, now: context.date)
                        case .region:
                            ForEach(RegionClassifier.groups(for: quakes)) { group in
                                RegionHeader(group: group)
                                rows(for: group.quakes, now: context.date)
                            }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: selectedID) { _, newValue in
                    guard let newValue else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
    }

    private var sortedByMagnitude: [Earthquake] {
        quakes.sorted { lhs, rhs in
            if lhs.magnitude != rhs.magnitude { return lhs.magnitude > rhs.magnitude }
            return lhs.time > rhs.time
        }
    }

    private func rows(for items: [Earthquake], now: Date) -> some View {
        ForEach(items) { quake in
            Button {
                onPick(quake)
            } label: {
                QuakeRow(
                    quake: quake,
                    isSelected: quake.id == selectedID,
                    distanceKm: distance(to: quake),
                    now: now
                )
            }
            .buttonStyle(.plain)
            .id(quake.id)
        }
    }

    // MARK: 底部

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if home == nil {
                Button(action: onOpenSettings) {
                    Label("设置“我的位置”以显示震中距", systemImage: "location")
                        .font(.caption)
                }
                .buttonStyle(.link)
            }
            Text("这里显示的是震后速报信息，不是地震预警。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func distance(to quake: Earthquake) -> Double? {
        guard let home else { return nil }
        return Geo.distanceKm(from: home.coordinate, to: quake.coordinate)
    }
}

/// 顶部数据条里的一格。
private struct SummaryCell: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// “按地区”模式下的分组标题。
private struct RegionHeader: View {
    let group: RegionClassifier.Group

    var body: some View {
        HStack(spacing: 6) {
            Text(group.name)
                .font(.subheadline.weight(.semibold))
            Text("\(group.quakes.count) 次")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text("最大 \(Fmt.magnitude(group.maxMagnitude)) 级")
                .font(.caption)
                .foregroundStyle(.secondary)
            Circle()
                .fill(MagnitudeStyle.color(group.maxMagnitude))
                .frame(width: 8, height: 8)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// 列表中的一行。
struct QuakeRow: View {
    let quake: Earthquake
    let isSelected: Bool
    let distanceKm: Double?
    let now: Date

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            MagnitudeBadge(magnitude: quake.magnitude)

            VStack(alignment: .leading, spacing: 3) {
                Text(quake.place)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(Fmt.relative(quake.time, now: now)) · \(Fmt.shortTime.string(from: quake.time)) · \(quake.sourceTag)\(quake.nonNaturalType.map { " · \($0)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 3) {
                Text("深 \(Fmt.depth(quake.depthKm))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let distanceKm {
                    Text(Fmt.shortDistance(distanceKm))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.24) : Color.clear)
        )
        .contentShape(Rectangle())
    }
}
