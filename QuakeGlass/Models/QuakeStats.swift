import Foundation

/// “数据洞察”用到的统计结果（纯计算，不依赖界面）。
struct QuakeStats {
    struct Bin: Identifiable {
        let id: Int
        let label: String
        let count: Int

        /// 画时间图时柱子的左右边界：第 n 根柱子占据横轴上 n 到 n+1 这一段，两边各留一点空隙。
        var barStart: Double { Double(id) + 0.12 }
        var barEnd: Double { Double(id) + 0.88 }
        /// 柱子的底边。
        var baseline: Int { 0 }
    }

    let total: Int
    /// 震级最大的一次地震。
    let strongest: Earthquake?
    /// 5.0 级及以上的次数。
    let countAtLeastFive: Int
    /// 按震级分档的次数，分档与 MagnitudeStyle.bands 一一对应。
    let magnitudeCounts: [Int]
    /// 按震源深度分档。
    let depthBins: [Bin]
    /// 按时间分组：范围不超过 1 天时按小时，否则按天（北京时间）。
    let timeBins: [Bin]
    /// 时间分组是否按小时。
    let timeIsHourly: Bool

    static let depthLabels = ["10 及以下", "10–30", "30–70", "70–300", "300 以上", "未提供"]

    /// 深度所在的分档序号。
    static func depthIndex(_ depthKm: Double?) -> Int {
        guard let depthKm else { return 5 }
        if depthKm <= 10 { return 0 }
        if depthKm <= 30 { return 1 }
        if depthKm <= 70 { return 2 }
        if depthKm <= 300 { return 3 }
        return 4
    }

    /// 震级所在的分档序号（与 MagnitudeStyle.bandIndex 相同的分界：3、4、5、6、7）。
    static func magnitudeIndex(_ magnitude: Double) -> Int {
        if magnitude < 3.0 { return 0 }
        if magnitude < 4.0 { return 1 }
        if magnitude < 5.0 { return 2 }
        if magnitude < 6.0 { return 3 }
        if magnitude < 7.0 { return 4 }
        return 5
    }

    init(quakes: [Earthquake], rangeSeconds: TimeInterval, now: Date = Date()) {
        total = quakes.count
        strongest = quakes.max { $0.magnitude < $1.magnitude }
        countAtLeastFive = quakes.filter { $0.magnitude >= 5.0 }.count

        var magnitudes = [Int](repeating: 0, count: 6)
        var depths = [Int](repeating: 0, count: 6)
        for quake in quakes {
            magnitudes[QuakeStats.magnitudeIndex(quake.magnitude)] += 1
            depths[QuakeStats.depthIndex(quake.depthKm)] += 1
        }
        magnitudeCounts = magnitudes

        var depthResult: [Bin] = []
        for index in 0..<6 {
            // “未提供”一档只在确实有这样的记录时才显示。
            if index == 5 && depths[index] == 0 { continue }
            depthResult.append(Bin(id: index, label: QuakeStats.depthLabels[index], count: depths[index]))
        }
        depthBins = depthResult

        let calendar = Fmt.beijingCalendar
        let hourly = rangeSeconds <= 86_400
        timeIsHourly = hourly

        var slots: [Bin] = []
        if hourly {
            // 从 24 小时前所在的整点到当前整点，共 25 个小时段，从旧到新。
            // （24 小时的时间窗口两端各落在一个不完整的小时段里，所以是 25 段。）
            let slotCount = 25
            let components = calendar.dateComponents([.year, .month, .day, .hour], from: now)
            let currentHour = calendar.date(from: components) ?? now
            var counts = [Int](repeating: 0, count: slotCount)
            let firstHour = currentHour.addingTimeInterval(-Double(slotCount - 1) * 3600)
            for quake in quakes {
                let offset = Int(floor(quake.time.timeIntervalSince(firstHour) / 3600))
                if offset >= 0 && offset < slotCount { counts[offset] += 1 }
            }
            for index in 0..<slotCount {
                let slotStart = firstHour.addingTimeInterval(Double(index) * 3600)
                let day = calendar.component(.day, from: slotStart)
                let hour = calendar.component(.hour, from: slotStart)
                // 带上日期，保证首尾两个同钟点的时段标签不重复。
                slots.append(Bin(id: index, label: "\(day)日\(hour)时", count: counts[index]))
            }
        } else {
            // N 天的时间窗口会跨 N+1 个自然日（第一天不完整），所以多取一天。
            let dayCount = max(1, Int((rangeSeconds / 86_400).rounded())) + 1
            let today = calendar.startOfDay(for: now)
            var countsByDay: [String: Int] = [:]
            for quake in quakes {
                countsByDay[Fmt.dayKey.string(from: quake.time), default: 0] += 1
            }
            for index in 0..<dayCount {
                let offset = index - (dayCount - 1)
                guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
                let key = Fmt.dayKey.string(from: day)
                slots.append(Bin(id: index, label: Fmt.dayLabel.string(from: day), count: countsByDay[key] ?? 0))
            }
        }
        timeBins = slots
    }

    /// 时间图横轴上要标出的位置：每隔几根柱子标一个，位置取柱子的正中（第 n 根柱子占据 n 到 n+1）。
    var timeTickPositions: [Double] {
        let step = max(1, Int((Double(timeBins.count) / 6.0).rounded(.up)))
        var positions: [Double] = []
        for index in timeBins.indices where index % step == 0 {
            positions.append(Double(index) + 0.5)
        }
        return positions
    }

    /// 时间图横轴的范围。
    var timeAxisDomain: ClosedRange<Double> {
        0.0...Double(max(1, timeBins.count))
    }

    /// 横轴某个位置对应的文字。
    func timeLabel(at position: Double) -> String {
        let index = Int(position.rounded(.down))
        guard timeBins.indices.contains(index) else { return "" }
        return timeBins[index].label
    }

    /// 横轴上要标出的刻度（每隔几个标一个，避免文字挤在一起）。
    var timeTickLabels: [String] {
        let step = max(1, Int((Double(timeBins.count) / 8.0).rounded(.up)))
        var labels: [String] = []
        for (index, bin) in timeBins.enumerated() where index % step == 0 {
            labels.append(bin.label)
        }
        return labels
    }
}
