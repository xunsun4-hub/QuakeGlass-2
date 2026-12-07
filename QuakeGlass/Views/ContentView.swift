import SwiftUI
import MapKit

/// 主窗口：全窗口地图，上面悬浮地震列表、详情、警告条和状态条。
struct ContentView: View {
    @Environment(QuakeStore.self) private var store
    @Environment(AssistantStore.self) private var assistant
    @Environment(\.openSettings) private var openSettings

    @AppStorage(PrefKey.timeRange) private var timeRange: TimeRange = PrefDefault.timeRange
    @AppStorage(PrefKey.listMode) private var listMode: ListMode = PrefDefault.listMode
    @AppStorage(PrefKey.enabledSources) private var enabledSources: String = PrefDefault.enabledSources
    @AppStorage(PrefKey.minMagnitudeShown) private var minMagnitude: Double = PrefDefault.minMagnitudeShown
    @AppStorage(PrefKey.mapStyle) private var mapStyle: MapStyleChoice = PrefDefault.mapStyle
    @AppStorage(PrefKey.homeName) private var homeName: String = PrefDefault.homeName
    @AppStorage(PrefKey.homeLatitude) private var homeLatitude: Double = 0
    @AppStorage(PrefKey.homeLongitude) private var homeLongitude: Double = 0
    @AppStorage(PrefKey.notifyEnabled) private var notifyEnabled: Bool = PrefDefault.notifyEnabled
    @AppStorage(PrefKey.majorEnabled) private var majorEnabled: Bool = PrefDefault.majorEnabled

    @State private var cameraPosition: MapCameraPosition = .region(MapDefaults.worldRegion)
    @State private var lastCamera: MapCamera?
    @State private var showList = true
    @State private var showInsights = false
    @State private var showPlaceSearch = false
    @State private var showAnalysis = false
    @State private var analysisFocus: Earthquake?
    @State private var searchPin: PickedPlace?

    // 动画状态
    @State private var didIntro = false
    @State private var flightToken = 0
    @State private var routePoints: [CLLocationCoordinate2D] = []
    @State private var routeAnimating = false
    @State private var routeTask: Task<Void, Never>?
    /// 在地图上直接点选的地震：人已经看着那里了，不需要再飞过去。
    @State private var tappedOnMapID: String?

    // MARK: 派生数据

    private var home: HomeLocation? {
        HomeLocation.resolve(name: homeName, latitude: homeLatitude, longitude: homeLongitude)
    }

    /// 当前时间范围和震级筛选下的地震，按时间从新到旧。
    private var visibleQuakes: [Earthquake] {
        let cutoff = timeRange.cutoff()
        return store.quakes.filter { $0.time >= cutoff && $0.magnitude >= minMagnitude }
    }

    /// 画在地图上的地震：数量有上限，并保证选中的那一个一定在其中。
    private func mapQuakes(from visible: [Earthquake]) -> [Earthquake] {
        var result = Array(visible.prefix(MapDefaults.maxAnnotations))
        if let selected = store.selectedQuake, !result.contains(where: { $0.id == selected.id }) {
            result.append(selected)
        }
        return result
    }

    // MARK: 界面

    var body: some View {
        let visible = visibleQuakes

        ZStack {
            QuakeMapView(
                quakes: mapQuakes(from: visible),
                selected: store.selectedQuake,
                home: home,
                routePoints: routePoints,
                routeAnimating: routeAnimating,
                searchPin: searchPin,
                style: mapStyle,
                position: $cameraPosition,
                onSelect: { quake in
                    tappedOnMapID = quake.id
                    store.selectedID = quake.id
                },
                onCameraChange: { camera in
                    lastCamera = camera
                }
            )
            .ignoresSafeArea()

            overlay(visible: visible)
        }
        .navigationTitle("震迹")
        .navigationSubtitle(store.statusLine)
        .toolbar {
            toolbarContent
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .sheet(isPresented: $showInsights) {
            InsightsView(
                quakes: visible,
                rangeLabel: timeRange.label,
                rangeSeconds: timeRange.span(),
                sourceName: store.sourceSummary
            )
        }
        .sheet(isPresented: $showPlaceSearch) {
            PlaceSearchView(title: "查找地点") { picked in
                searchPin = picked
                fly(to: picked.coordinate, distance: 600_000)
            }
        }
        .sheet(isPresented: $showAnalysis) {
            AssistantView(focus: analysisFocus)
                .environment(assistant)
        }
        .task {
            assistant.attach(to: store)
            store.start()
            await playIntro()
            await runDemoIfRequested()
            if notifyEnabled || majorEnabled {
                await Notifier.shared.requestAuthorization()
            }
        }
        .onChange(of: timeRange) {
            Task { await store.refresh() }
        }
        .onChange(of: enabledSources) {
            Task { await store.refresh(force: true) }
        }
        .onChange(of: store.selectedID) { _, newValue in
            selectionChanged(to: newValue)
        }
    }

    private func overlay(visible: [Earthquake]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if showList {
                QuakeListPanel(
                    quakes: visible,
                    selectedID: store.selectedID,
                    home: home,
                    rangeLabel: timeRange.label,
                    mode: $listMode,
                    onPick: { quake in
                        tappedOnMapID = nil
                        if store.selectedID == quake.id {
                            flyToQuake(quake)
                        } else {
                            store.selectedID = quake.id
                        }
                    },
                    onOpenSettings: {
                        openSettings()
                    }
                )
                .frame(width: 336)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            VStack(spacing: 12) {
                if let alert = store.pendingAlerts.first {
                    AlertBanner(
                        quake: alert,
                        moreCount: store.pendingAlerts.count - 1,
                        onView: {
                            tappedOnMapID = nil
                            store.selectedID = alert.id
                            store.acknowledgeAllAlerts()
                        },
                        onDismiss: {
                            store.acknowledgeAllAlerts()
                        }
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                HStack(alignment: .top, spacing: 0) {
                    Spacer(minLength: 0)
                    if let quake = store.selectedQuake {
                        QuakeDetailPanel(
                            quake: quake,
                            home: home,
                            onLocate: {
                                flyToQuake(quake)
                            },
                            onAnalyze: {
                                analysisFocus = quake
                                showAnalysis = true
                            },
                            onClose: {
                                store.selectedID = nil
                            }
                        )
                        .frame(width: 330)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }

                Spacer(minLength: 0)

                HStack(alignment: .bottom, spacing: 12) {
                    MapQuickControls(
                        hasHome: home != nil,
                        onChina: {
                            animateCamera(to: .region(MapDefaults.chinaRegion), duration: 1.4)
                        },
                        onWorld: {
                            animateCamera(to: .region(MapDefaults.worldRegion), duration: 1.4)
                        },
                        onHome: {
                            if let home {
                                fly(to: home.coordinate, distance: 900_000)
                            }
                        }
                    )
                    Spacer(minLength: 0)
                    VStack(spacing: 8) {
                        if assistant.unread > 0, let latest = assistant.latestAutomatic {
                            AssistantChip(message: latest, count: assistant.unread) {
                                analysisFocus = nil
                                showAnalysis = true
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        StatusPill(
                            title: statusTitle,
                            detail: statusDetail,
                            isWarning: store.errorMessage != nil || store.fallbackNote != nil || store.isStale,
                            isLoading: store.isLoading && store.lastUpdated == nil
                        )
                    }
                    Spacer(minLength: 0)
                    // 给系统的地图缩放按钮留出位置。
                    Color.clear.frame(width: 52, height: 1)
                }
            }
        }
        .padding(12)
        .animation(.spring(duration: 0.45, bounce: 0.18), value: store.selectedID)
        .animation(.spring(duration: 0.45, bounce: 0.18), value: showList)
        .animation(.spring(duration: 0.45, bounce: 0.18), value: store.pendingAlerts.count)
        .animation(.spring(duration: 0.45, bounce: 0.18), value: assistant.unread)
    }

    // MARK: 状态条文字

    private var statusTitle: String {
        if let error = store.errorMessage, store.lastUpdated == nil {
            return "数据加载失败：\(error)"
        }
        var text = store.statusLine
        if visibleQuakes.count > MapDefaults.maxAnnotations {
            text += " · 地图只画出最新的 \(MapDefaults.maxAnnotations) 条"
        }
        return text
    }

    private var statusDetail: String? {
        if let error = store.errorMessage, store.lastUpdated != nil {
            return "最近一次刷新失败（\(error)），显示的是之前的数据"
        }
        if store.isStale {
            return "数据已有一段时间没有更新，请检查网络"
        }
        return store.fallbackNote
    }

    // MARK: 工具栏

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                showList.toggle()
            } label: {
                Label("地震列表", systemImage: "sidebar.left")
            }
            .help("显示或隐藏地震列表")
        }

        ToolbarItem(placement: .principal) {
            Picker("时间范围", selection: $timeRange) {
                ForEach(TimeRange.allCases) { range in
                    Text(range.label).tag(range)
                }
            }
            .pickerStyle(.segmented)
            .help("显示的时间范围")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                showPlaceSearch = true
            } label: {
                Label("查找地点", systemImage: "magnifyingglass")
            }
            .help("查找地点，可到街道、社区")

            Menu {
                Picker("最小震级", selection: $minMagnitude) {
                    Text("全部").tag(0.0)
                    Text("3.0 级及以上").tag(3.0)
                    Text("4.0 级及以上").tag(4.0)
                    Text("5.0 级及以上").tag(5.0)
                    Text("6.0 级及以上").tag(6.0)
                }
                .pickerStyle(.inline)

                Picker("地图样式", selection: $mapStyle) {
                    ForEach(MapStyleChoice.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("筛选与样式", systemImage: "line.3.horizontal.decrease.circle")
            }
            .help("震级筛选与地图样式")

            Button {
                showInsights = true
            } label: {
                Label("数据洞察", systemImage: "chart.bar.xaxis")
            }
            .help("统计图表")

            Button {
                analysisFocus = nil
                showAnalysis = true
            } label: {
                Label("智能分析", systemImage: "sparkles")
            }
            .help(assistant.unread > 0 ? "有 \(assistant.unread) 条新的简报或解读" : "用本地模型或你配置的模型接口解读数据")

            Button {
                Task { await store.refresh(force: true) }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .disabled(store.isLoading)
            .help("立即刷新数据")

            SettingsLink {
                Label("设置", systemImage: "gearshape")
            }
            .help("设置")
        }
    }

    // MARK: 界面检查

    /// 自动构建时用来截图检查界面的启动参数（例如 `--demo detail`），平时不会用到。
    private func runDemoIfRequested() async {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--demo"), arguments.indices.contains(index + 1) else { return }
        let name = arguments[index + 1]
        // 等数据加载出来，再等开场动画结束。
        for _ in 0..<40 where store.quakes.isEmpty {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(3))
        switch name {
        case "detail":
            store.selectedID = store.quakes.first?.id
        case "insights":
            showInsights = true
        case "analysis":
            showAnalysis = true
        case "chat":
            assistant.loadDemoConversation()
            showAnalysis = true
        case "live":
            // 连着本机（自动构建时是模拟的）模型服务，走一遍提问、解读和简报。
            showAnalysis = true
            try? await Task.sleep(for: .seconds(3))
            assistant.send("今天有哪些值得注意的地震？")
            if let first = store.quakes.first {
                assistant.explain(first)
            }
            assistant.requestBriefing()
        case "search":
            showPlaceSearch = true
        case "settings":
            openSettings()
        default:
            break
        }
    }

    // MARK: 动画

    /// 启动时从全球视野飞入中国及周边。
    private func playIntro() async {
        guard !didIntro else { return }
        didIntro = true
        try? await Task.sleep(for: .milliseconds(700))
        // 启动后如果已经有选中的地震（例如点通知进来），就不再播放开场动画。
        guard store.selectedID == nil else { return }
        animateCamera(to: .region(MapDefaults.chinaRegion), duration: 2.2)
    }

    private func animateCamera(to position: MapCameraPosition, duration: Double) {
        flightToken += 1
        withAnimation(.easeInOut(duration: duration)) {
            cameraPosition = position
        }
    }

    /// 选中项变化：需要时飞到震中，并画出从“我的位置”到震中的航线。
    private func selectionChanged(to newValue: String?) {
        guard let newValue, let quake = store.quakes.first(where: { $0.id == newValue }) else {
            clearRoute()
            return
        }
        if tappedOnMapID == newValue {
            // 在地图上点选的：只画航线，不移动镜头。
            drawRoute(to: quake.coordinate)
        } else {
            flyToQuake(quake)
        }
        tappedOnMapID = nil
    }

    private func flyToQuake(_ quake: Earthquake) {
        drawRoute(to: quake.coordinate)
        fly(to: quake.coordinate, distance: MapDefaults.focusDistance)
    }

    /// 像航班一样飞过去：先拉高到航线中点上空，再俯冲到目的地。距离很近时直接平移。
    private func fly(to target: CLLocationCoordinate2D, distance: Double) {
        flightToken += 1
        let token = flightToken

        let start = lastCamera?.centerCoordinate ?? MapDefaults.chinaRegion.center
        let startDistance = lastCamera?.distance ?? 9_000_000
        let travelMeters = Geo.distanceKm(from: start, to: target) * 1000
        let destination = MapCamera(
            centerCoordinate: target,
            distance: distance,
            heading: 0,
            pitch: MapDefaults.focusPitch
        )

        if travelMeters < 400_000 {
            withAnimation(.easeInOut(duration: 1.1)) {
                cameraPosition = .camera(destination)
            }
            return
        }

        let apogee = min(18_000_000, max(startDistance, max(2_500_000, travelMeters * 1.5)))
        let middle = Geo.intermediate(from: start, to: target, fraction: 0.5)
        withAnimation(.easeInOut(duration: 1.1)) {
            cameraPosition = .camera(MapCamera(centerCoordinate: middle, distance: apogee, heading: 0, pitch: 0))
        }
        Task {
            try? await Task.sleep(for: .milliseconds(1100))
            // 这期间如果又发起了新的飞行，就放弃这一段。
            guard token == flightToken else { return }
            withAnimation(.easeInOut(duration: 1.6)) {
                cameraPosition = .camera(destination)
            }
        }
    }

    /// 逐段画出从“我的位置”到目的地的大圆航线。
    private func drawRoute(to target: CLLocationCoordinate2D) {
        routeTask?.cancel()
        guard let home else {
            routePoints = []
            routeAnimating = false
            return
        }
        let path = Geo.greatCirclePath(from: home.coordinate, to: target, segments: 36)
        routePoints = [path[0]]
        routeAnimating = true
        routeTask = Task {
            for index in 1..<path.count {
                try? await Task.sleep(for: .milliseconds(45))
                if Task.isCancelled { return }
                routePoints = Array(path.prefix(index + 1))
            }
            routeAnimating = false
        }
    }

    private func clearRoute() {
        routeTask?.cancel()
        routePoints = []
        routeAnimating = false
    }
}

/// 悬浮在地图上的快捷按钮（Liquid Glass 按钮）。
struct MapQuickControls: View {
    let hasHome: Bool
    let onChina: () -> Void
    let onWorld: () -> Void
    let onHome: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onChina) {
                    Label("全国", systemImage: "map")
                }
                Button(action: onWorld) {
                    Label("全球", systemImage: "globe.asia.australia")
                }
                if hasHome {
                    Button(action: onHome) {
                        Label("我的位置", systemImage: "house")
                    }
                }
            }
            .buttonStyle(.glass)
        }
    }
}

/// 底部的状态条：数据来源、更新时间，以及需要用户知道的异常情况。
struct StatusPill: View {
    let title: String
    let detail: String?
    let isWarning: Bool
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                    .foregroundStyle(isWarning ? Color.orange : Color.green)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 520)
        .glassEffect(
            isWarning ? Glass.regular.tint(Color.orange.opacity(0.35)) : Glass.regular,
            in: .rect(cornerRadius: 16)
        )
    }
}

/// 窗口顶部的重要警告条。
struct AlertBanner: View {
    let quake: Earthquake
    /// 除这一条之外还有多少条未确认的重要警告。
    let moreCount: Int
    let onView: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.white)
                .symbolEffect(.pulse)

            VStack(alignment: .leading, spacing: 2) {
                Text("重要警告 · \(Fmt.magnitude(quake.magnitude)) 级地震")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("\(quake.place) · \(Fmt.shortTime.string(from: quake.time))（北京时间）" + (moreCount > 0 ? " · 另有 \(moreCount) 条" : ""))
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button("查看", action: onView)
                .buttonStyle(.borderedProminent)
                .tint(Color.white.opacity(0.25))
            Button("知道了", action: onDismiss)
                .buttonStyle(.bordered)
                .tint(Color.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 640)
        .glassEffect(Glass.regular.tint(Color.red.opacity(0.75)), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
    }
}
