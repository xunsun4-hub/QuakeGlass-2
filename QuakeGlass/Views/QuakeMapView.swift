import SwiftUI
import MapKit

/// 地图相关的默认值。
enum MapDefaults {
    /// 默认视野：中国及周边。中心有意偏西、范围放宽，
    /// 这样窗口左侧的列表面板不会挡住新疆、西藏一带（国内地震最多的地区）。
    static let chinaRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 36.0, longitude: 96.0),
        span: MKCoordinateSpan(latitudeDelta: 46.0, longitudeDelta: 88.0)
    )

    /// 全球视野（以东亚—太平洋一侧为中心）。
    static let worldRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 20.0, longitude: 115.0),
        span: MKCoordinateSpan(latitudeDelta: 150.0, longitudeDelta: 300.0)
    )

    /// 地图上最多绘制的震中标记数，超出时只画最新的这些，避免拖动地图时卡顿。
    static let maxAnnotations = 500

    /// 飞到某个地点后的观察高度（米）和俯角（度）。
    static let focusDistance = 1_200_000.0
    static let focusPitch = 40.0
}

/// 全窗口地图：震中圆点、“我的位置”标记、从“我的位置”到选中震中的大圆航线，以及查找到的地点。
struct QuakeMapView: View {
    let quakes: [Earthquake]
    let selected: Earthquake?
    let home: HomeLocation?
    /// 航线上已经画出的部分（至少两个点才会画）。
    let routePoints: [CLLocationCoordinate2D]
    /// 航线是否还在延伸中；延伸时在线的前端画一个移动的光点。
    let routeAnimating: Bool
    /// “查找地点”选中的地点。
    let searchPin: PickedPlace?
    let style: MapStyleChoice
    @Binding var position: MapCameraPosition
    let onSelect: (Earthquake) -> Void
    let onCameraChange: (MapCamera) -> Void

    var body: some View {
        Map(position: $position) {
            if routePoints.count >= 2 {
                MapPolyline(coordinates: routePoints, contourStyle: .geodesic)
                    .stroke(Color.accentColor.opacity(0.95), lineWidth: 2.5)
            }

            ForEach(quakes) { quake in
                Annotation(quake.place, coordinate: quake.coordinate, anchor: .center) {
                    QuakeDot(quake: quake, isSelected: quake.id == selected?.id)
                        .onTapGesture {
                            onSelect(quake)
                        }
                }
                .annotationTitles(.hidden)
            }

            if routeAnimating, let head = routePoints.last {
                Annotation("航线", coordinate: head, anchor: .center) {
                    RouteHead()
                }
                .annotationTitles(.hidden)
            }

            if let home {
                Annotation("我的位置", coordinate: home.coordinate, anchor: .center) {
                    HomeMarker()
                }
            }

            if let searchPin {
                Marker(searchPin.name, systemImage: "mappin", coordinate: searchPin.coordinate)
                    .tint(.blue)
            }
        }
        .mapStyle(resolvedStyle)
        .mapControls {
            MapZoomStepper()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            onCameraChange(context.camera)
        }
    }

    private var resolvedStyle: MapStyle {
        switch style {
        case .threeD:
            return .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false)
        case .classic:
            return .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false)
        case .satellite:
            return .imagery(elevation: .realistic)
        }
    }
}

/// 震中圆点：颜色和大小随震级变化。选中的，以及一小时内新发生的，外面有一圈向外扩散的光环。
struct QuakeDot: View {
    let quake: Earthquake
    let isSelected: Bool

    var body: some View {
        let size = MagnitudeStyle.dotSize(quake.magnitude)
        let color = MagnitudeStyle.color(quake.magnitude)
        let isRecent = Date().timeIntervalSince(quake.time) < 3600

        ZStack {
            if isSelected || isRecent {
                PulseRing(color: color, baseSize: size)
            }
            if isSelected {
                Circle()
                    .stroke(color, lineWidth: 2.5)
                    .frame(width: size + 12, height: size + 12)
            }
            Circle()
                .fill(color.opacity(isSelected ? 0.92 : 0.62))
                .overlay(
                    Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: isSelected ? 2 : 1)
                )
                .frame(width: size, height: size)
        }
        // 留出光环的位置，也让小圆点更容易点中。
        .frame(width: size + 16, height: size + 16)
        .contentShape(Circle())
        .help("\(Fmt.magnitude(quake.magnitude)) 级 · \(quake.place)")
        .accessibilityLabel("\(Fmt.magnitude(quake.magnitude)) 级，\(quake.place)")
    }
}

/// 一圈不断向外扩散并淡出的光环。
struct PulseRing: View {
    let color: Color
    let baseSize: CGFloat

    @State private var expanded = false

    var body: some View {
        Circle()
            .stroke(color, lineWidth: 2)
            .frame(width: baseSize, height: baseSize)
            .scaleEffect(expanded ? 2.8 : 1.0)
            .opacity(expanded ? 0.0 : 0.85)
            .animation(.easeOut(duration: 1.8).repeatForever(autoreverses: false), value: expanded)
            .onAppear {
                expanded = true
            }
            .allowsHitTesting(false)
    }
}

/// 航线前端的光点。
struct RouteHead: View {
    var body: some View {
        Circle()
            .fill(Color.white)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 2.5))
            .shadow(color: Color.accentColor.opacity(0.8), radius: 6)
            .allowsHitTesting(false)
    }
}

/// “我的位置”标记。
struct HomeMarker: View {
    var body: some View {
        Image(systemName: "house.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(6)
            .background(Color.accentColor, in: Circle())
            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .help("我的位置")
    }
}
