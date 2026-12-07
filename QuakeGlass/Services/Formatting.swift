import Foundation

/// 文字格式化。时间统一按北京时间（UTC+8）显示。
enum Fmt {
    /// 北京时间。中国自 1991 年起不实行夏令时，全年为 UTC+8。
    static let beijing: TimeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600) ?? .current

    static var beijingCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = beijing
        return calendar
    }

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = beijing
        formatter.dateFormat = format
        return formatter
    }

    /// 例：2026年12月6日 19:26:08
    static let fullTime = makeFormatter("yyyy年M月d日 HH:mm:ss")
    /// 例：12月6日 19:26
    static let shortTime = makeFormatter("M月d日 HH:mm")
    /// 例：19:26
    static let clock = makeFormatter("HH:mm")
    /// 例：2026-12-06（用于按天分组）
    static let dayKey = makeFormatter("yyyy-MM-dd")
    /// 例：2026年12月6日
    static let dayText = makeFormatter("yyyy年M月d日")
    /// 例：19:32:05
    static let secondsClock = makeFormatter("HH:mm:ss")
    /// 例：12/6
    static let dayLabel = makeFormatter("M/d")

    /// 震级，保留一位小数。
    static func magnitude(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    /// 相对时间：刚刚、5 分钟前、3 小时前、2 天前。
    /// 列表里用的发震时刻：今天（北京时间）的只写时分，例如“23:23”；其他日子写“12月6日 23:23”。
    static func listTime(_ date: Date, now: Date = Date()) -> String {
        dayKey.string(from: date) == dayKey.string(from: now) ? clock.string(from: date) : shortTime.string(from: date)
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) 小时前" }
        return "\(Int(seconds / 86_400)) 天前"
    }

    static func latitude(_ value: Double) -> String {
        let prefix = value >= 0 ? "北纬" : "南纬"
        return "\(prefix) \(String(format: "%.2f", abs(value)))°"
    }

    static func longitude(_ value: Double) -> String {
        let prefix = value >= 0 ? "东经" : "西经"
        return "\(prefix) \(String(format: "%.2f", abs(value)))°"
    }

    /// 震源深度。
    static func depth(_ km: Double?) -> String {
        guard let km else { return "未提供" }
        if abs(km - km.rounded()) < 0.05 {
            return "\(Int(km.rounded())) 千米"
        }
        return "\(String(format: "%.1f", km)) 千米"
    }

    /// 取整后的距离，带“约”字：50 千米以内取整到 5，以上取整到 10。
    static func roundedDistance(_ km: Double) -> String {
        "约 \(roundedDistanceValue(km)) 公里"
    }

    /// 列表里用的短格式，例：320 公里
    static func shortDistance(_ km: Double) -> String {
        "\(roundedDistanceValue(km)) 公里"
    }

    static func roundedDistanceValue(_ km: Double) -> Int {
        if km < 50 {
            return max(5, Int((km / 5).rounded()) * 5)
        }
        return Int((km / 10).rounded()) * 10
    }

    /// 保留两位有效数字。
    static func twoSignificant(_ x: Double) -> Double {
        guard x > 0, x.isFinite else { return 0 }
        let exponent = floor(log10(x))
        let factor = pow(10.0, exponent - 1)
        return (x / factor).rounded() * factor
    }

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "-": "⁻",
    ]

    /// 科学计数法表示的能量，例：2.0×10¹² 焦耳
    static func energy(_ joules: Double) -> String {
        guard joules > 0, joules.isFinite else { return "—" }
        var exponent = Int(floor(log10(joules)))
        var mantissa = joules / pow(10.0, Double(exponent))
        mantissa = (mantissa * 10).rounded() / 10
        if mantissa >= 10 {
            mantissa /= 10
            exponent += 1
        }
        let exponentText = String(String(exponent).map { superscripts[$0] ?? $0 })
        return "\(String(format: "%.1f", mantissa))×10\(exponentText) 焦耳"
    }

    /// TNT 当量的通俗表示（两位有效数字），例：480 吨、1.5 万吨、4.8 亿吨
    static func tntEquivalent(_ joules: Double) -> String {
        guard joules > 0, joules.isFinite else { return "—" }
        let tons = joules / Geo.joulesPerTonTNT
        if tons < 1 {
            let kilograms = twoSignificant(tons * 1000)
            if kilograms < 1 { return "不足 1 千克" }
            return "\(Int(kilograms.rounded())) 千克"
        }
        let rounded = twoSignificant(tons)
        if rounded < 10_000 {
            return "\(Int(rounded.rounded())) 吨"
        }
        if rounded < 100_000_000 {
            let wan = rounded / 10_000
            return wan < 10 ? "\(String(format: "%.1f", wan)) 万吨" : "\(Int(wan.rounded())) 万吨"
        }
        let yi = rounded / 100_000_000
        return yi < 10 ? "\(String(format: "%.1f", yi)) 亿吨" : "\(Int(yi.rounded())) 亿吨"
    }
}
