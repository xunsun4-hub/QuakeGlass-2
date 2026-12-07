import Foundation

/// 把地震按“地区”归类，用于“按地区”列表。
///
/// 归类只依据数据来源自己给出的地名文字，不根据经纬度去猜：
/// - 中国地震台网发布的国内地震，地名以省级行政区的简称开头（如“青海玉树州杂多县”“台湾花莲县海域”）；
/// - USGS 的地名通常以“, 国家或地区”结尾（如“…, Papua New Guinea”）。
enum RegionClassifier {
    /// 省级行政区简称。三个字的写在前面。
    static let provinces: [String] = [
        "内蒙古", "黑龙江",
        "北京", "天津", "河北", "山西", "辽宁", "吉林", "上海", "江苏", "浙江", "安徽",
        "福建", "江西", "山东", "河南", "湖北", "湖南", "广东", "广西", "海南", "重庆",
        "四川", "贵州", "云南", "西藏", "陕西", "甘肃", "青海", "宁夏", "新疆",
        "台湾", "香港", "澳门",
    ]

    /// 没有以省级行政区简称开头的台网地名（境外地震，以及东海、南海等海域的地震）。
    static let otherLabel = "境外及海域"

    /// 分组标题。
    static func displayName(for province: String) -> String {
        switch province {
        case "台湾": return "中国台湾地区"
        case "香港": return "中国香港"
        case "澳门": return "中国澳门"
        default: return province
        }
    }

    static func region(for quake: Earthquake) -> String {
        switch quake.source {
        case .cenc:
            for province in provinces where quake.place.hasPrefix(province) {
                return displayName(for: province)
            }
            return otherLabel
        case .bmkg:
            return "印度尼西亚及周边"
        case .geonet:
            return "新西兰及周边"
        case .nrcan:
            return "加拿大及周边"
        case .hko:
            return quake.place
        case .usgs, .emsc, .gfz, .ga, .ingv:
            // 这些机构的地名多为“某地, 国家或地区”，取最后一个逗号后面的部分。
            let text = quake.originalPlace ?? quake.place
            guard let range = text.range(of: ", ", options: .backwards) else { return text }
            let tail = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if tail.isEmpty { return text }
            // EMSC 的地名全是大写，改成首字母大写，这样能和其他机构的同名地区归到一起。
            return tail == tail.uppercased() && tail.count > 3 ? tail.capitalized : tail
        }
    }

    struct Group: Identifiable {
        let name: String
        /// 该地区的地震，按时间从新到旧。
        let quakes: [Earthquake]
        let maxMagnitude: Double

        var id: String { name }
    }

    /// 按地区分组。次数多的地区排在前面，次数相同时最大震级高的在前；“境外及海域”固定排在最后。
    static func groups(for quakes: [Earthquake]) -> [Group] {
        var buckets: [String: [Earthquake]] = [:]
        for quake in quakes {
            buckets[region(for: quake), default: []].append(quake)
        }

        var result: [Group] = []
        for (name, items) in buckets {
            let sorted = items.sorted { $0.time > $1.time }
            let maxMagnitude = items.map(\.magnitude).max() ?? 0
            result.append(Group(name: name, quakes: sorted, maxMagnitude: maxMagnitude))
        }

        result.sort { lhs, rhs in
            if (lhs.name == otherLabel) != (rhs.name == otherLabel) {
                return rhs.name == otherLabel
            }
            if lhs.quakes.count != rhs.quakes.count {
                return lhs.quakes.count > rhs.quakes.count
            }
            if lhs.maxMagnitude != rhs.maxMagnitude {
                return lhs.maxMagnitude > rhs.maxMagnitude
            }
            return lhs.name < rhs.name
        }
        return result
    }
}
