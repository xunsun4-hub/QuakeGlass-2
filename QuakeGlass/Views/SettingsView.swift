import SwiftUI

/// 设置窗口。
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("数据", systemImage: "antenna.radiowaves.left.and.right") {
                DataSettingsTab()
            }
            Tab("提醒", systemImage: "bell.badge") {
                AlertSettingsTab()
            }
            Tab("位置", systemImage: "location") {
                LocationSettingsTab()
            }
            Tab("智能分析", systemImage: "sparkles") {
                AnalysisSettingsTab()
            }
            Tab("关于", systemImage: "info.circle") {
                AboutTab()
            }
        }
        .frame(width: 560, height: 560)
    }
}

// MARK: - 数据

private struct DataSettingsTab: View {
    @Environment(QuakeStore.self) private var store

    @AppStorage(PrefKey.enabledSources) private var enabledSources: String = PrefDefault.enabledSources
    @AppStorage(PrefKey.refreshSeconds) private var refreshSeconds: Double = PrefDefault.refreshSeconds
    @AppStorage(PrefKey.showMenuBarExtra) private var showMenuBarExtra: Bool = PrefDefault.showMenuBarExtra

    private var globalSources: [QuakeSource] { QuakeSource.allCases.filter(\.isGlobal) }
    private var regionalSources: [QuakeSource] { QuakeSource.allCases.filter { !$0.isGlobal } }

    /// 某个来源是否启用（读写保存在设置里的那一串来源代号）。
    private func isEnabled(_ source: QuakeSource) -> Binding<Bool> {
        Binding(
            get: { SourceSelection.parse(enabledSources).contains(source) },
            set: { isOn in
                var current = SourceSelection.parse(enabledSources)
                current.removeAll { $0 == source }
                if isOn { current.append(source) }
                enabledSources = SourceSelection.format(current)
            }
        )
    }

    private func sourceToggle(_ source: QuakeSource) -> some View {
        Toggle(isOn: isEnabled(source)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(source.fullName)
                Text(source.coverage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(globalSources) { source in
                    sourceToggle(source)
                }
            } header: {
                Text("数据来源：全球")
            } footer: {
                Text("可以同时启用多个来源。同一次地震被多家机构报告时会合并成一条：列表和地图使用排在最前面的机构给出的参数，详情里可以对比各家的结果。是否为同一次地震，按发震时刻、震中位置和震级是否接近来判断，极少数情况下可能合并错或没合并上。")
            }

            Section {
                ForEach(regionalSources) { source in
                    sourceToggle(source)
                }
            } header: {
                Text("数据来源：区域机构")
            } footer: {
                Text("区域机构最多每 3 分钟取一次。所有来源给出的都是震后发布的测定结果，不是地震预警；一次地震要等机构测定完成后才会出现，其中《中国地震台网速报目录》的页面注明“不定期更新”，可能比发震时刻晚十几分钟甚至更久。")
            }

            Section("刷新") {
                Picker("刷新间隔", selection: $refreshSeconds) {
                    Text("1 分钟").tag(60.0)
                    Text("2 分钟").tag(120.0)
                    Text("5 分钟").tag(300.0)
                    Text("10 分钟").tag(600.0)
                }
                LabeledContent("当前状态", value: store.statusLine)
                if !store.activeSources.isEmpty {
                    LabeledContent("这次取到数据的来源", value: store.sourceSummary)
                }
                if let note = store.fallbackNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = store.errorMessage {
                    Text("最近一次刷新失败：\(error)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("菜单栏") {
                Toggle("在菜单栏显示图标", isOn: $showMenuBarExtra)
            }
        }
        .formStyle(.grouped)
        .onChange(of: enabledSources) {
            Task { await store.refresh(force: true) }
        }
    }
}

// MARK: - 提醒

private struct AlertSettingsTab: View {
    @AppStorage(PrefKey.notifyEnabled) private var notifyEnabled: Bool = PrefDefault.notifyEnabled
    @AppStorage(PrefKey.notifyMinMagnitude) private var notifyMinMagnitude: Double = PrefDefault.notifyMinMagnitude
    @AppStorage(PrefKey.nearbyEnabled) private var nearbyEnabled: Bool = PrefDefault.nearbyEnabled
    @AppStorage(PrefKey.nearbyRadiusKm) private var nearbyRadiusKm: Double = PrefDefault.nearbyRadiusKm
    @AppStorage(PrefKey.nearbyMinMagnitude) private var nearbyMinMagnitude: Double = PrefDefault.nearbyMinMagnitude
    @AppStorage(PrefKey.majorEnabled) private var majorEnabled: Bool = PrefDefault.majorEnabled
    @AppStorage(PrefKey.majorMinMagnitude) private var majorMinMagnitude: Double = PrefDefault.majorMinMagnitude
    @AppStorage(PrefKey.majorNearbyMinMagnitude) private var majorNearbyMinMagnitude: Double = PrefDefault.majorNearbyMinMagnitude
    @AppStorage(PrefKey.alarmSoundEnabled) private var alarmSoundEnabled: Bool = PrefDefault.alarmSoundEnabled
    @AppStorage(PrefKey.homeName) private var homeName: String = PrefDefault.homeName

    @State private var permissionText = "正在查询…"

    var body: some View {
        Form {
            Section {
                Toggle("开启重要警告", isOn: $majorEnabled)
                Picker("任何地点，震级达到", selection: $majorMinMagnitude) {
                    magnitudeOptions([5.5, 6.0, 6.5, 7.0, 7.5])
                }
                .disabled(!majorEnabled)
                Picker("我的位置附近，震级达到", selection: $majorNearbyMinMagnitude) {
                    magnitudeOptions([3.5, 4.0, 4.5, 5.0, 5.5])
                }
                .disabled(!majorEnabled || !nearbyEnabled)
                Toggle("重要警告时播放提示音", isOn: $alarmSoundEnabled)
                    .disabled(!majorEnabled)
            } header: {
                Text("重要警告")
            } footer: {
                Text("重要警告会发出标有“重要”的系统通知，连续播放提示音，让程序坞图标持续跳动，并在主窗口顶部显示红色警告条。macOS 上能穿透勿扰模式和静音的“重要警报”需要苹果单独批准的权限，本应用没有这项权限，所以开着勿扰模式（专注模式）时，通知仍可能被系统暂时收起。")
            }

            Section {
                Toggle("发现新地震时通知我", isOn: $notifyEnabled)
                Picker("任何地点，震级达到", selection: $notifyMinMagnitude) {
                    magnitudeOptions([4.0, 4.5, 5.0, 5.5, 6.0])
                }
                .disabled(!notifyEnabled)
            } header: {
                Text("普通通知")
            }

            Section {
                Toggle("单独关注我的位置附近", isOn: $nearbyEnabled)
                Picker("“附近”的范围", selection: $nearbyRadiusKm) {
                    Text("100 公里以内").tag(100.0)
                    Text("200 公里以内").tag(200.0)
                    Text("300 公里以内").tag(300.0)
                    Text("500 公里以内").tag(500.0)
                    Text("1000 公里以内").tag(1000.0)
                }
                .disabled(!nearbyEnabled)
                Picker("附近的普通通知，震级达到", selection: $nearbyMinMagnitude) {
                    magnitudeOptions([2.0, 2.5, 3.0, 3.5, 4.0])
                }
                .disabled(!nearbyEnabled || !notifyEnabled)
                if homeName.isEmpty {
                    Text("还没有设置“我的位置”，这一组设置暂时不起作用。可以到“位置”里设置。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("我的位置附近")
            }

            Section {
                LabeledContent("系统通知权限", value: permissionText)
                Button("发送一条测试通知") {
                    Task {
                        await Notifier.shared.requestAuthorization()
                        Notifier.shared.postTest()
                        permissionText = await Notifier.shared.authorizationDescription()
                    }
                }
                Button("试听重要警告提示音") {
                    Notifier.shared.playAlarm()
                }
                .disabled(!alarmSoundEnabled)
            } header: {
                Text("检查")
            } footer: {
                Text("提醒只在本应用运行时有效（关闭窗口后应用仍在菜单栏运行）。提醒是在数据源发布地震信息之后才发出的，属于震后速报，不是地震预警。")
            }
        }
        .formStyle(.grouped)
        .task {
            permissionText = await Notifier.shared.authorizationDescription()
        }
    }

    private func magnitudeOptions(_ values: [Double]) -> some View {
        ForEach(values, id: \.self) { value in
            Text("\(Fmt.magnitude(value)) 级").tag(value)
        }
    }
}

// MARK: - 位置

private struct LocationSettingsTab: View {
    @AppStorage(PrefKey.homeName) private var homeName: String = PrefDefault.homeName
    @AppStorage(PrefKey.homeLatitude) private var homeLatitude: Double = 0
    @AppStorage(PrefKey.homeLongitude) private var homeLongitude: Double = 0

    @State private var showSearch = false
    @State private var note: String?
    @State private var manualLatitude: Double = 0
    @State private var manualLongitude: Double = 0
    @State private var placeCount: Int?

    private var home: HomeLocation? {
        HomeLocation.resolve(name: homeName, latitude: homeLatitude, longitude: homeLongitude)
    }

    var body: some View {
        Form {
            Section {
                if let home {
                    LabeledContent("当前位置", value: home.name)
                    LabeledContent("经纬度", value: "\(Fmt.latitude(home.latitude))，\(Fmt.longitude(home.longitude))")
                } else {
                    LabeledContent("当前位置", value: "未设置")
                }
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    Button("查找并选择地点…") {
                        showSearch = true
                    }
                    if home != nil {
                        Button("清除") {
                            homeName = ""
                            homeLatitude = 0
                            homeLongitude = 0
                            note = nil
                        }
                    }
                }
            } header: {
                Text("我的位置")
            } footer: {
                Text("“我的位置”用来计算震中距、判断“附近地震”和在地图上画出到震中的连线。它只保存在这台电脑上；应用不使用系统定位。")
            }

            Section {
                TextField("纬度（北纬为正，南纬为负）", value: $manualLatitude, format: .number.precision(.fractionLength(0...4)))
                TextField("经度（东经为正，西经为负）", value: $manualLongitude, format: .number.precision(.fractionLength(0...4)))
                Button("使用这组经纬度") {
                    applyManualCoordinate()
                }
            } header: {
                Text("手动填写经纬度")
            }

            Section {
                if let placeCount {
                    LabeledContent("内置地名", value: "\(placeCount) 条")
                }
            } header: {
                Text("地名库")
            } footer: {
                Text("内置地名库收录全国的省、市、县、乡镇和街道（含香港特别行政区、澳门特别行政区和台湾省）以及海外各国首都和重要城市，可以离线查找；其中乡镇、街道只有名称，选定时会联网确定具体位置。社区、村、道路和具体场所通过联网查找。")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showSearch) {
            PlaceSearchView(title: "选择我的位置") { picked in
                homeName = picked.name
                homeLatitude = picked.latitude
                homeLongitude = picked.longitude
                note = picked.note
            }
        }
        .task {
            placeCount = await PlaceDirectory.shared.placeCount()
        }
    }

    private func applyManualCoordinate() {
        guard (-90.0...90.0).contains(manualLatitude), (-180.0...180.0).contains(manualLongitude) else {
            note = "经纬度超出范围：纬度应在 -90 到 90 之间，经度应在 -180 到 180 之间。"
            return
        }
        homeName = "自定义位置"
        homeLatitude = manualLatitude
        homeLongitude = manualLongitude
        note = nil
    }
}

// MARK: - 智能分析

private struct AnalysisSettingsTab: View {
    @AppStorage(PrefKey.aiBaseURL) private var baseURL: String = PrefDefault.aiBaseURL
    @AppStorage(PrefKey.aiModel) private var model: String = PrefDefault.aiModel
    @AppStorage(PrefKey.aiProactive) private var proactive: Bool = PrefDefault.aiProactive
    @AppStorage(PrefKey.aiProactiveNotify) private var proactiveNotify: Bool = PrefDefault.aiProactiveNotify
    @AppStorage(PrefKey.aiProactiveRemote) private var proactiveRemote: Bool = PrefDefault.aiProactiveRemote

    @State private var apiKey = ""
    @State private var models: [String] = []
    @State private var statusText: String?
    @State private var statusIsError = false
    @State private var isLoading = false

    private var config: AIConfig {
        AIConfig(baseURL: baseURL, model: model, apiKey: apiKey)
    }

    var body: some View {
        Form {
            Section {
                TextField("接口地址", text: $baseURL, prompt: Text(PrefDefault.aiBaseURL))
                SecureField("API Key（本机 Ollama 不需要）", text: $apiKey)
                    .onSubmit {
                        saveKey()
                    }
                HStack {
                    Button("使用本机 Ollama") {
                        baseURL = PrefDefault.aiBaseURL
                        apiKey = ""
                        saveKey()
                        Task { await loadModels() }
                    }
                    Button("保存密钥并获取模型列表") {
                        saveKey()
                        Task { await loadModels() }
                    }
                    .disabled(isLoading)
                    if isLoading {
                        ProgressView().controlSize(.small)
                    }
                }
            } header: {
                Text("模型接口（OpenAI 兼容）")
            } footer: {
                Text("本机的 Ollama 默认地址是 \(PrefDefault.aiBaseURL)，不需要密钥。也可以填写其他提供 OpenAI 兼容接口的服务地址（通常以 /v1 结尾）和它的 API Key。用域名访问的远程接口必须是 https；localhost、局域网主机名和 IP 地址可以用 http。密钥保存在系统钥匙串里。")
            }

            Section {
                if models.isEmpty {
                    TextField("模型名称", text: $model, prompt: Text("例如 qwen3:8b"))
                } else {
                    Picker("模型", selection: $model) {
                        if !models.contains(model) {
                            Text(model.isEmpty ? "请选择" : model).tag(model)
                        }
                        ForEach(models, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                }
                if let statusText {
                    Label(statusText, systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(statusIsError ? Color.orange : Color.green)
                        .font(.caption)
                }
            } header: {
                Text("模型")
            } footer: {
                Text("模型只用来解读和归纳应用里已有的地震数据。它的回答可能出错，不是官方信息，也不能预测地震。接口在本机时，数据不会离开这台电脑；接口在别处时，当前列表里的地震数据和你的问题会发送给对方。")
            }
            Section {
                Toggle("主动服务", isOn: $proactive)
                Toggle("解读完成后再发一条通知", isOn: $proactiveNotify)
                    .disabled(!proactive)
                Toggle("接口不在本机时也主动调用", isOn: $proactiveRemote)
                    .disabled(!proactive)
            } header: {
                Text("主动服务")
            } footer: {
                Text("打开后，应用会在你没有提问的情况下自己调用模型：每天北京时间 7 点以后第一次取到数据时，按主窗口当前的时间范围和筛选生成一份简报；有新地震触发提醒时，自动生成一段解读，显示在对话窗口和这次地震的详情里。默认只在接口位于本机（地址是 localhost，例如 Ollama）时才这样做，数据不离开这台电脑。打开最后一项后，应用会自动把当前列表数据发给你填写的远程接口，可能产生费用。主动生成的内容同样可能有误，请以发布机构的信息为准。")
            }
        }
        .formStyle(.grouped)
        .task {
            apiKey = KeychainStore.readAPIKey()
            await loadModels()
        }
    }

    private func saveKey() {
        if !KeychainStore.saveAPIKey(apiKey) {
            statusText = "密钥没能保存到钥匙串"
            statusIsError = true
        }
    }

    private func loadModels() async {
        isLoading = true
        defer { isLoading = false }
        let current = config
        do {
            let list = try await AIClient.listModels(config: current)
            models = list
            if list.isEmpty {
                statusText = "已连接，但接口上没有可用的模型"
                statusIsError = true
            } else {
                statusText = "已连接，找到 \(list.count) 个模型"
                statusIsError = false
                if model.isEmpty, let first = list.first {
                    model = first
                }
            }
        } catch {
            models = []
            statusText = AIClient.describe(error, config: current)
            statusIsError = true
        }
    }
}

// MARK: - 关于

private struct AboutTab: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("震迹", value: "版本 \(version)")
                Text("一个面向中国大陆用户的地震速报查看工具：在地图上查看最新地震，按设定发出提醒。")
                    .font(.callout)
            }

            Section("重要说明") {
                Text("本应用显示的是震后速报，不是地震预警。地震预警是在破坏性地震波到达之前的几秒到几十秒发出的警报，按规定由省级以上地震工作主管部门统一发布。需要预警服务，请使用手机系统自带的地震预警功能，或当地地震部门公布的官方渠道。")
                Text("信息从数据源发布到本应用显示，中间有延迟（数据源自身的测定时间，加上最长一个刷新间隔）。请不要把本应用用于任何与人身安全直接相关的决策。")
            }
            .font(.callout)

            Section("数据与许可") {
                Text("地震数据来自你在“数据”页启用的机构：\(QuakeSource.allCases.map(\.fullName).joined(separator: "、"))。其中《中国地震台网速报目录》由中国地震台网中心产出，在国家地震科学数据中心（data.earthquake.cn）发布。震级、位置等参数以发布机构为准。")
                Text("国内行政区划名称与坐标：AreaCity-JsSpider-StatsGov（MIT 许可），坐标取自高德开放平台并换算为 WGS-84。海外城市坐标：GeoNames（CC BY 4.0）。")
                Text("地图、联网地点查找和所在地查询由 Apple 地图提供；在中国大陆，其地图数据来自高德。")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}
