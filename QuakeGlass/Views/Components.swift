import SwiftUI

/// 震级的配色与标记大小。全应用（列表、地图、图表、图例）共用同一套分档。
enum MagnitudeStyle {
    struct Band: Identifiable {
        let id: Int
        let label: String
        /// 落在该档内的一个代表震级，用来取颜色。
        let sample: Double
    }

    /// 图例与统计图使用的分档。
    static let bands: [Band] = [
        Band(id: 0, label: "3.0 以下", sample: 2.5),
        Band(id: 1, label: "3.0–3.9", sample: 3.5),
        Band(id: 2, label: "4.0–4.9", sample: 4.5),
        Band(id: 3, label: "5.0–5.9", sample: 5.5),
        Band(id: 4, label: "6.0–6.9", sample: 6.5),
        Band(id: 5, label: "7.0 及以上", sample: 7.5),
    ]

    /// 震级所在的分档序号（0…5）。
    static func bandIndex(_ magnitude: Double) -> Int {
        if magnitude < 3.0 { return 0 }
        if magnitude < 4.0 { return 1 }
        if magnitude < 5.0 { return 2 }
        if magnitude < 6.0 { return 3 }
        if magnitude < 7.0 { return 4 }
        return 5
    }

    static func color(_ magnitude: Double) -> Color {
        switch bandIndex(magnitude) {
        case 0: return Color(red: 0.22, green: 0.70, blue: 0.38)
        case 1: return Color(red: 0.99, green: 0.84, blue: 0.16)
        case 2: return Color(red: 0.98, green: 0.66, blue: 0.11)
        case 3: return Color(red: 0.96, green: 0.45, blue: 0.13)
        case 4: return Color(red: 0.87, green: 0.19, blue: 0.18)
        default: return Color(red: 0.56, green: 0.20, blue: 0.72)
        }
    }

    /// 叠在震级底色上的文字颜色，保证对比度。
    static func textColor(_ magnitude: Double) -> Color {
        switch bandIndex(magnitude) {
        case 1, 2, 3: return .black
        default: return .white
        }
    }

    /// 地图上震中圆点的直径：震级越大圆点越大。
    static func dotSize(_ magnitude: Double) -> CGFloat {
        let size = 6.0 + (magnitude - 2.0) * 5.5
        return CGFloat(min(40.0, max(10.0, size)))
    }
}

/// 面板的统一圆角。
enum PanelStyle {
    static let corner: CGFloat = 22
}

extension View {
    /// 悬浮在地图之上的 Liquid Glass 面板：先按圆角裁切内容，再铺上玻璃材质。
    func glassPanel(cornerRadius: CGFloat = PanelStyle.corner) -> some View {
        self
            .clipShape(.rect(cornerRadius: cornerRadius))
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}

/// 带底色的震级数字。
struct MagnitudeBadge: View {
    let magnitude: Double
    var size: CGFloat = 42

    var body: some View {
        Text(Fmt.magnitude(magnitude))
            .font(.system(size: size * 0.40, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(MagnitudeStyle.textColor(magnitude))
            .frame(width: size, height: size)
            .background(
                MagnitudeStyle.color(magnitude),
                in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            )
            .accessibilityLabel("\(Fmt.magnitude(magnitude)) 级")
    }
}

/// “标签 — 数值”一行。
struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            // 标签不换行、不截断；剩下的宽度优先给右边的内容，内容放不下时换行而不是截断。
            Text(label)
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 0)
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .font(.callout)
    }
}

/// 震级颜色图例。
struct MagnitudeLegend: View {
    var body: some View {
        HStack(spacing: 8) {
            ForEach(MagnitudeStyle.bands) { band in
                HStack(spacing: 3) {
                    Circle()
                        .fill(MagnitudeStyle.color(band.sample))
                        .frame(width: 7, height: 7)
                    Text(band.label)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("震级颜色图例")
    }
}
