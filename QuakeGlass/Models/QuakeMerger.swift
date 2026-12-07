import Foundation
import CoreLocation

/// 把多个机构的记录合并：同一次地震只保留一条主记录，其他机构的结果挂在它下面。
///
/// 判断“同一次地震”的条件（必须同时满足）：
/// - 发震时刻相差不超过 45 秒；
/// - 震中相距不超过 300 公里；
/// - 震级相差不超过 1.5；
/// - 同一家机构的两条记录永远不合并（一家机构不会把同一次地震报两遍）。
///
/// 各机构用的台站和算法不同，同一次地震的时刻、位置、震级略有出入是正常的；
/// 上面的门槛是经验值，极少数情况下可能把相邻的两次地震并在一起，或者没能把同一次地震并上。
enum QuakeMerger {
    static let maxTimeGap: TimeInterval = 45
    static let maxDistanceKm: Double = 300
    static let maxMagnitudeGap: Double = 1.5

    static func isSameEvent(_ a: Earthquake, _ b: Earthquake) -> Bool {
        guard abs(a.time.timeIntervalSince(b.time)) <= maxTimeGap else { return false }
        guard abs(a.magnitude - b.magnitude) <= maxMagnitudeGap else { return false }
        return Geo.distanceKm(from: a.coordinate, to: b.coordinate) <= maxDistanceKm
    }

    /// 合并多家机构的记录，返回按时间从新到旧排列的结果。
    static func merge(_ records: [Earthquake]) -> [Earthquake] {
        let bySource = Dictionary(grouping: records, by: \.source)
        var groups: [[Earthquake]] = []
        // 按“分钟”分桶，只需要和时间相邻的几组比较。
        var buckets: [Int: [Int]] = [:]

        func bucket(of record: Earthquake) -> Int {
            Int((record.time.timeIntervalSince1970 / 60).rounded(.down))
        }

        // 按优先顺序逐家机构处理，所以每一组里最先放进去的就是主记录。
        for source in QuakeSource.allCases {
            guard let list = bySource[source], !list.isEmpty else { continue }

            // 找出这家机构的记录与已有各组之间所有可能的配对。
            var pairs: [(record: Int, group: Int, gap: TimeInterval)] = []
            for (recordIndex, record) in list.enumerated() {
                let center = bucket(of: record)
                for neighbour in (center - 1)...(center + 1) {
                    for groupIndex in buckets[neighbour] ?? [] {
                        guard let primary = groups[groupIndex].first, isSameEvent(primary, record) else { continue }
                        pairs.append((recordIndex, groupIndex, abs(primary.time.timeIntervalSince(record.time))))
                    }
                }
            }

            // 时刻最接近的先配对；每条记录只进一组，每组只收这家机构的一条记录。
            pairs.sort { $0.gap < $1.gap }
            var usedRecords = Set<Int>()
            var usedGroups = Set<Int>()
            for pair in pairs where !usedRecords.contains(pair.record) && !usedGroups.contains(pair.group) {
                groups[pair.group].append(list[pair.record])
                usedRecords.insert(pair.record)
                usedGroups.insert(pair.group)
            }

            // 没配上的记录各自成为新的一组。
            for (recordIndex, record) in list.enumerated() where !usedRecords.contains(recordIndex) {
                groups.append([record])
                buckets[bucket(of: record), default: []].append(groups.count - 1)
            }
        }

        var merged: [Earthquake] = []
        merged.reserveCapacity(groups.count)
        for group in groups {
            guard var primary = group.first else { continue }
            primary.alternates = Array(group.dropFirst())
            merged.append(primary)
        }
        merged.sort { $0.time > $1.time }
        return merged
    }
}
