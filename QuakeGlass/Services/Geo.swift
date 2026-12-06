import Foundation
import CoreLocation

/// 地理与物理量的计算。
enum Geo {
    /// 两点间的地表距离（千米）。使用 CoreLocation 在 WGS-84 椭球面上的测地距离。
    static func distanceKm(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let la = CLLocation(latitude: a.latitude, longitude: a.longitude)
        let lb = CLLocation(latitude: b.latitude, longitude: b.longitude)
        return la.distance(from: lb) / 1000.0
    }

    /// 从 a 看向 b 的初始方位角（度，正北为 0，顺时针增大，范围 0..<360）。
    /// 按球面大圆公式计算，只用来判断八个方位，精度足够。
    static func bearingDegrees(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let phi1 = a.latitude * .pi / 180
        let phi2 = b.latitude * .pi / 180
        let dLambda = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLambda) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dLambda)
        let theta = atan2(y, x) * 180 / .pi
        return normalizedDegrees(theta)
    }

    static func normalizedDegrees(_ degrees: Double) -> Double {
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// 八方位名称：北、东北、东、东南、南、西南、西、西北。
    static func compass8(_ degrees: Double) -> String {
        let names = ["北", "东北", "东", "东南", "南", "西南", "西", "西北"]
        let index = Int((normalizedDegrees(degrees) + 22.5) / 45.0) % 8
        return names[index]
    }

    /// 大圆航线上从 a 到 b 的插值点，fraction 取 0（a 点）到 1（b 点）。
    static func intermediate(
        from a: CLLocationCoordinate2D,
        to b: CLLocationCoordinate2D,
        fraction: Double
    ) -> CLLocationCoordinate2D {
        let phi1 = a.latitude * .pi / 180
        let lambda1 = a.longitude * .pi / 180
        let phi2 = b.latitude * .pi / 180
        let lambda2 = b.longitude * .pi / 180

        // 两点间的角距离（半正矢公式）。
        let sinHalfPhi = sin((phi2 - phi1) / 2)
        let sinHalfLambda = sin((lambda2 - lambda1) / 2)
        let h = sinHalfPhi * sinHalfPhi + cos(phi1) * cos(phi2) * sinHalfLambda * sinHalfLambda
        let delta = 2 * asin(min(1.0, sqrt(h)))
        let sinDelta = sin(delta)

        // 两点重合，或恰好互为对跖点（大圆不唯一）时，退回到简单的线性插值。
        if delta < 1e-9 || abs(sinDelta) < 1e-9 {
            return CLLocationCoordinate2D(
                latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                longitude: a.longitude + (b.longitude - a.longitude) * fraction
            )
        }

        let weightA = sin((1 - fraction) * delta) / sinDelta
        let weightB = sin(fraction * delta) / sinDelta
        let x = weightA * cos(phi1) * cos(lambda1) + weightB * cos(phi2) * cos(lambda2)
        let y = weightA * cos(phi1) * sin(lambda1) + weightB * cos(phi2) * sin(lambda2)
        let z = weightA * sin(phi1) + weightB * sin(phi2)
        let phi = atan2(z, sqrt(x * x + y * y))
        let lambda = atan2(y, x)
        return CLLocationCoordinate2D(latitude: phi * 180 / .pi, longitude: lambda * 180 / .pi)
    }

    /// 大圆航线上等间隔的一串点（含两端），用于逐段画出航线。
    static func greatCirclePath(
        from a: CLLocationCoordinate2D,
        to b: CLLocationCoordinate2D,
        segments: Int
    ) -> [CLLocationCoordinate2D] {
        let count = max(1, segments)
        var points: [CLLocationCoordinate2D] = []
        points.reserveCapacity(count + 1)
        for index in 0...count {
            points.append(intermediate(from: a, to: b, fraction: Double(index) / Double(count)))
        }
        return points
    }

    /// 地震波辐射能量的估算值（焦耳）。
    /// 古登堡–里克特能量关系：lg E = 1.5 M + 4.8（E 的单位为焦耳）。
    /// 该关系原本针对面波震级，这里只用于给出量级参考。
    static func energyJoules(magnitude: Double) -> Double {
        pow(10.0, 1.5 * magnitude + 4.8)
    }

    /// 1 吨 TNT 当量对应的能量（焦耳），按定义取 4.184×10⁹。
    static let joulesPerTonTNT = 4.184e9
}
