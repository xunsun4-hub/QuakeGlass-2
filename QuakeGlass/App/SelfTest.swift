import Foundation
import CoreLocation

/// 自检：用内置的样例数据检查解析、计算和地名库等逻辑，再实际访问一次数据源。
/// 运行方式：`震迹.app/Contents/MacOS/QuakeGlass --selftest`（自动构建流程里会执行）。
/// 逻辑检查有任何一项不通过，进程以非零状态退出；联网检查只报告结果，不影响退出状态。
enum SelfTest {
    private static var failures = 0
    private static var passed = 0

    private static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
            print("  通过  \(name)")
        } else {
            failures += 1
            print("  失败  \(name)  \(detail())")
        }
    }

    private static func near(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool {
        abs(a - b) <= tolerance
    }

    @MainActor
    static func runAndExit() -> Never {
        Task {
            let ok = await run()
            exit(ok ? 0 : 1)
        }
        dispatchMain()
    }

    @MainActor
    static func run() async -> Bool {
        print("== 震迹 自检 ==")
        PrefDefault.register()

        testCENC()
        testUSGS()
        testGeo()
        testFormatting()
        testRangesAndRegions()
        testRules()
        testStats()
        testAI()
        testPlaceParsing()
        await testBundledPlaces()
        await liveChecks()

        print("== 逻辑检查：通过 \(passed) 项，失败 \(failures) 项 ==")
        return failures == 0
    }

    // MARK: 数据解析

    private static func testCENC() {
        print("[中国地震台网 数据解析]")
        let arrayText = """
        [{"id":"1","CATA_ID":"CD20230806022728.00","SAVE_TIME":"2023-08-06 02:33:59","O_TIME":"2023-08-06 02:27:28","EPI_LAT":"37.16","EPI_LON":"116.34","EPI_DEPTH":10,"AUTO_FLAG":"M","EQ_TYPE":"M","M":"5.5","LOCATION_C":"山东德州市平原县","NEW_DID":"CD20230806022728"},
         {"O_TIME":"2023-08-05 10:00:00","EPI_LAT":-20.5,"EPI_LON":"-70.25","EPI_DEPTH":"35","AUTO_FLAG":"A","M":6.1,"LOCATION_C":"智利北部"},
         {"O_TIME":"bad","EPI_LAT":"1","EPI_LON":"2","M":"3"}]
        """
        let list = (try? CENCProvider.parse(Data(arrayText.utf8))) ?? []
        check("数组格式：解析出 2 条有效记录", list.count == 2, "实际 \(list.count)")
        if list.count == 2 {
            let first = list[0]
            check("按时间从新到旧排序", first.id == "cenc:CD20230806022728", first.id)
            check("发震时刻按北京时间换算", first.time.timeIntervalSince1970 == 1_691_260_048, "\(first.time.timeIntervalSince1970)")
            let firstNumbersMatch = near(first.latitude, 37.16, 1e-9) && near(first.longitude, 116.34, 1e-9)
            check("字符串形式的数值", firstNumbersMatch && near(first.magnitude, 5.5, 1e-9))
            check("数值形式的深度", first.depthKm == 10)
            check("正式测定标记", first.status == .reviewed)
            check("地名", first.place == "山东德州市平原县")
            let second = list[1]
            check("南纬、西经为负值", near(second.latitude, -20.5, 1e-9) && near(second.longitude, -70.25, 1e-9))
            check("字符串形式的深度", second.depthKm == 35)
            check("自动测定标记", second.status == .automatic)
        }

        let wrapped = """
        ({"shuju":[{"O_TIME":"2024-01-01 08:00:00","EPI_LAT":"30.1","EPI_LON":"101.2","EPI_DEPTH":8,"AUTO_FLAG":"M","M":"4.2","LOCATION_C":"四川甘孜州康定市","CATA_ID":"X1"}],"jieguo":"1","page":"1","num":20})
        """
        let wrappedList = (try? CENCProvider.parse(Data(wrapped.utf8))) ?? []
        check("带括号外壳的格式：解析出 1 条", wrappedList.count == 1, "实际 \(wrappedList.count)")
        check("格式不对时报错而不是崩溃", (try? CENCProvider.parse(Data("<html>".utf8))) == nil)
    }

    private static func testUSGS() {
        print("[USGS 数据解析]")
        let text = """
        {"type":"FeatureCollection","metadata":{"count":4},"features":[
         {"type":"Feature","properties":{"mag":6.3,"place":"76 km SSW of Kokopo, Papua New Guinea","time":1700000000000,"url":"https://earthquake.usgs.gov/earthquakes/eventpage/us1","status":"reviewed","tsunami":1,"magType":"mww","type":"earthquake"},"geometry":{"type":"Point","coordinates":[152.1,-4.9,35.5]},"id":"us1"},
         {"type":"Feature","properties":{"mag":4.6,"place":"Fiji region","time":1700000100000,"url":null,"status":"automatic","tsunami":0,"magType":"mb","type":"earthquake"},"geometry":{"type":"Point","coordinates":[178.2,-17.8,null]},"id":"us2"},
         {"type":"Feature","properties":{"mag":4.7,"place":"x","time":1700000200000,"type":"quarry blast"},"geometry":{"type":"Point","coordinates":[1,2,3]},"id":"us3"},
         {"type":"Feature","properties":{"mag":null,"place":"y","time":1700000300000,"type":"earthquake"},"geometry":{"type":"Point","coordinates":[1,2,3]},"id":"us4"}]}
        """
        let list = (try? USGSProvider.parse(Data(text.utf8))) ?? []
        check("只保留有震级的地震事件", list.count == 2, "实际 \(list.count)")
        if list.count == 2 {
            let newest = list[0]
            check("按时间从新到旧排序", newest.id == "usgs:us2", newest.id)
            check("深度缺失时为空", newest.depthKm == nil)
            check("不符合句式的地名原样保留", newest.place == "Fiji region" && newest.originalPlace == nil)
            let older = list[1]
            check("毫秒时间戳换算", older.time.timeIntervalSince1970 == 1_700_000_000)
            check("经纬度顺序（先经度后纬度）", near(older.longitude, 152.1, 1e-9) && near(older.latitude, -4.9, 1e-9))
            check("地名改写为中文语序", older.place == "Kokopo, Papua New Guinea 南西南方向 76 公里", older.place)
            check("保留来源原文", older.originalPlace == "76 km SSW of Kokopo, Papua New Guinea")
            let olderIsReviewed = (older.status == .reviewed)
            check("海啸标记与测定类型", older.tsunamiFlag && olderIsReviewed && older.magnitudeType == "mww")
        }
        check("正方位的地名改写", USGSProvider.localizedPlace("12 km N of Hualien City, Taiwan") == "Hualien City, Taiwan 以北 12 公里")
    }

    // MARK: 计算

    private static func testGeo() {
        print("[地理计算]")
        let beijing = CLLocationCoordinate2D(latitude: 39.9042, longitude: 116.4074)
        let shanghai = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        let distance = Geo.distanceKm(from: beijing, to: shanghai)
        check("北京—上海距离约 1067 公里", distance > 1060 && distance < 1075, "\(distance)")
        let bearing = Geo.bearingDegrees(from: beijing, to: shanghai)
        check("北京看上海的方位角约 153°", near(bearing, 153.07, 0.2), "\(bearing)")
        let compassNames = [Geo.compass8(bearing), Geo.compass8(0), Geo.compass8(350), Geo.compass8(44), Geo.compass8(270)]
        check("八方位名称", compassNames == ["东南", "北", "北", "东北", "西"], "\(compassNames)")
        let middle = Geo.intermediate(
            from: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            to: CLLocationCoordinate2D(latitude: 0, longitude: 90),
            fraction: 0.5
        )
        check("大圆中点", near(middle.latitude, 0, 1e-6) && near(middle.longitude, 45, 1e-6))
        let across = Geo.intermediate(
            from: CLLocationCoordinate2D(latitude: 10, longitude: 170),
            to: CLLocationCoordinate2D(latitude: 10, longitude: -170),
            fraction: 0.5
        )
        check("跨越 180° 经线的大圆中点", near(abs(across.longitude), 180, 1e-6) && near(across.latitude, 10.151, 0.01), "\(across)")
        let path = Geo.greatCirclePath(from: beijing, to: shanghai, segments: 36)
        let pathStartsAtOrigin = near(path[0].latitude, beijing.latitude, 1e-9)
        let pathEndsAtTarget = near(path[path.count - 1].longitude, shanghai.longitude, 1e-6)
        check("航线分段点数", path.count == 37 && pathStartsAtOrigin && pathEndsAtTarget)
        check("能量估算 M5 ≈ 2.0×10¹² 焦耳", near(Geo.energyJoules(magnitude: 5) / 1e12, 1.995, 0.01))
    }

    private static func testFormatting() {
        print("[文字格式]")
        check("能量的科学计数法", Fmt.energy(Geo.energyJoules(magnitude: 5)) == "2.0×10¹² 焦耳", Fmt.energy(Geo.energyJoules(magnitude: 5)))
        check("TNT 当量（吨）", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 5)) == "480 吨", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 5)))
        check("TNT 当量（万吨）", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 6)) == "1.5 万吨", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 6)))
        check("TNT 当量（亿吨）", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 9)) == "4.8 亿吨", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 9)))
        check("TNT 当量（千克）", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 3)) == "480 千克", Fmt.tntEquivalent(Geo.energyJoules(magnitude: 3)))
        let roundedDistances = [Fmt.roundedDistanceValue(123), Fmt.roundedDistanceValue(47), Fmt.roundedDistanceValue(3)]
        check("距离取整", roundedDistances == [120, 45, 5], "\(roundedDistances)")
        let depthTexts = [Fmt.depth(10), Fmt.depth(35.5), Fmt.depth(nil)]
        check("深度", depthTexts == ["10 千米", "35.5 千米", "未提供"], "\(depthTexts)")
        let coordinateTexts = [Fmt.latitude(-20.5), Fmt.longitude(116.34)]
        check("经纬度", coordinateTexts == ["南纬 20.50°", "东经 116.34°"], "\(coordinateTexts)")
        check("北京时间", Fmt.fullTime.string(from: Date(timeIntervalSince1970: 1_691_260_048)) == "2023年8月6日 02:27:28", Fmt.fullTime.string(from: Date(timeIntervalSince1970: 1_691_260_048)))
        let now = Date(timeIntervalSince1970: 1_000_000)
        let relativeTexts = [
            Fmt.relative(now.addingTimeInterval(-30), now: now),
            Fmt.relative(now.addingTimeInterval(-300), now: now),
            Fmt.relative(now.addingTimeInterval(-7200), now: now),
            Fmt.relative(now.addingTimeInterval(-200_000), now: now),
        ]
        check("相对时间", relativeTexts == ["刚刚", "5 分钟前", "2 小时前", "2 天前"], "\(relativeTexts)")
    }

    private static func sample(
        _ id: String,
        source: QuakeSource = .cenc,
        magnitude: Double,
        latitude: Double = 30,
        longitude: Double = 100,
        depth: Double? = 10,
        place: String = "测试地点",
        original: String? = nil,
        time: Date = Date()
    ) -> Earthquake {
        Earthquake(
            id: id, source: source, time: time, latitude: latitude, longitude: longitude,
            depthKm: depth, magnitude: magnitude, magnitudeType: nil, place: place,
            originalPlace: original, status: .reviewed, detailURL: nil, tsunamiFlag: false
        )
    }

    private static func testRangesAndRegions() {
        print("[时间范围与地区归类]")
        // 北京时间 2026-12-06 19:30:00 当天的 0 点。
        let now = Date(timeIntervalSince1970: 1_796_556_600)
        check("“今日”从北京时间 0 点算起", TimeRange.today.cutoff(now: now).timeIntervalSince1970 == 1_796_486_400, "\(TimeRange.today.cutoff(now: now).timeIntervalSince1970)")
        check("24 小时范围", TimeRange.day.cutoff(now: now).timeIntervalSince1970 == 1_796_556_600 - 86_400)

        check("台网地名归到省份", RegionClassifier.region(for: sample("a", magnitude: 4, place: "青海玉树州杂多县")) == "青海")
        check("三个字的省份简称", RegionClassifier.region(for: sample("b", magnitude: 4, place: "内蒙古阿拉善盟阿拉善左旗")) == "内蒙古")
        check("台湾地区的分组名称", RegionClassifier.region(for: sample("c", magnitude: 4, place: "台湾花莲县海域")) == "中国台湾地区")
        check("境外地震", RegionClassifier.region(for: sample("d", magnitude: 6, place: "日本本州东岸近海")) == RegionClassifier.otherLabel)
        check("USGS 地名取国家或地区", RegionClassifier.region(for: sample("e", source: .usgs, magnitude: 6, place: "x", original: "76 km SSW of Kokopo, Papua New Guinea")) == "Papua New Guinea")

        let groups = RegionClassifier.groups(for: [
            sample("1", magnitude: 3.1, place: "新疆阿克苏地区库车市"),
            sample("2", magnitude: 4.4, place: "新疆喀什地区叶城县"),
            sample("3", magnitude: 5.0, place: "西藏那曲市巴青县"),
            sample("4", magnitude: 7.0, place: "堪察加东岸远海"),
        ])
        let groupNames = groups.map { $0.name }
        check("按地区分组并排序", groupNames == ["新疆", "西藏", RegionClassifier.otherLabel], "\(groupNames)")
        check("分组内的最大震级", groups.first?.maxMagnitude == 4.4)
    }

    private static func testRules() {
        print("[提醒规则]")
        let home = HomeLocation(name: "北京", latitude: 39.9, longitude: 116.4)
        let rules = NotifyRules(
            enabled: true, globalMinMagnitude: 5.0, nearbyEnabled: true, nearbyRadiusKm: 300, nearbyMinMagnitude: 3.0,
            majorEnabled: true, majorMinMagnitude: 6.0, majorNearbyMinMagnitude: 4.5, home: home
        )
        // 距北京约 100 公里和约 2000 公里的两个位置。
        let nearLat = 40.8, nearLon = 116.4
        let farLat = 30.0, farLon = 100.0
        check("远处 6.2 级：重要警告", rules.level(for: sample("a", magnitude: 6.2, latitude: farLat, longitude: farLon)) == .major)
        check("远处 5.2 级：普通通知", rules.level(for: sample("b", magnitude: 5.2, latitude: farLat, longitude: farLon)) == .normal)
        check("远处 3.2 级：不提醒", rules.level(for: sample("c", magnitude: 3.2, latitude: farLat, longitude: farLon)) == .none)
        check("附近 4.6 级：重要警告", rules.level(for: sample("d", magnitude: 4.6, latitude: nearLat, longitude: nearLon)) == .major)
        check("附近 3.2 级：普通通知", rules.level(for: sample("e", magnitude: 3.2, latitude: nearLat, longitude: nearLon)) == .normal)
        check("附近 2.0 级：不提醒", rules.level(for: sample("f", magnitude: 2.0, latitude: nearLat, longitude: nearLon)) == .none)
        var off = rules
        off.enabled = false
        off.majorEnabled = false
        check("全部关闭时不提醒", off.level(for: sample("g", magnitude: 8.0, latitude: nearLat, longitude: nearLon)) == .none)
        var noHome = rules
        noHome.home = nil
        check("未设置位置时附近规则不生效", noHome.level(for: sample("h", magnitude: 4.6, latitude: nearLat, longitude: nearLon)) == .none)
    }

    private static func testStats() {
        print("[统计]")
        let now = Date(timeIntervalSince1970: 1_796_556_600)
        let quakes = [
            sample("1", magnitude: 2.5, depth: 5, time: now.addingTimeInterval(-600)),
            sample("2", magnitude: 3.5, depth: 20, time: now.addingTimeInterval(-7200)),
            sample("3", magnitude: 5.5, depth: nil, time: now.addingTimeInterval(-90_000)),
            sample("4", magnitude: 7.2, depth: 400, time: now.addingTimeInterval(-200_000)),
        ]
        let stats = QuakeStats(quakes: quakes, rangeSeconds: 7 * 86_400, now: now)
        check("总数与 5 级以上次数", stats.total == 4 && stats.countAtLeastFive == 2)
        check("最大震级", stats.strongest?.id == "4")
        check("震级分档", stats.magnitudeCounts == [1, 1, 0, 1, 0, 1], "\(stats.magnitudeCounts)")
        let depthCounts = stats.depthBins.map { $0.count }
        check("深度分档", depthCounts == [1, 1, 0, 0, 1, 1], "\(depthCounts)")
        let dailyCounts = stats.timeBins.map { $0.count }
        let dailyTotal = dailyCounts.reduce(0, +)
        check("按天分组共 8 天、合计 4 次", dailyCounts.count == 8 && dailyTotal == 4 && !stats.timeIsHourly, "\(dailyCounts)")
        let hourly = QuakeStats(quakes: quakes, rangeSeconds: 86_400, now: now)
        let hourlyCounts = hourly.timeBins.map { $0.count }
        let hourlyTotal = hourlyCounts.reduce(0, +)
        check("按小时分组共 25 段、落入 2 次", hourlyCounts.count == 25 && hourlyTotal == 2 && hourly.timeIsHourly, "\(hourlyCounts)")
        let hourlyLabels = Set(hourly.timeBins.map { $0.label })
        check("小时段标签不重复", hourlyLabels.count == 25)
    }

    private static func testAI() {
        print("[模型接口]")
        let line = AIClient.parseStreamLine("data: {\"id\":\"1\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"你好\"}}]}")
        check("流式数据取出正文", line.text == "你好" && line.done == false)
        check("流结束标记", AIClient.parseStreamLine("data: [DONE]").done)
        let keepAlive = AIClient.parseStreamLine(": keep-alive")
        let emptyDelta = AIClient.parseStreamLine("data: {\"choices\":[{\"delta\":{}}]}")
        check("无关的行被忽略", keepAlive.text == nil && emptyDelta.text == nil)
        let models = (try? AIClient.parseModelList(Data("{\"object\":\"list\",\"data\":[{\"id\":\"qwen3:8b\"},{\"id\":\"gemma3:4b\"}]}".utf8))) ?? []
        check("模型列表", models == ["gemma3:4b", "qwen3:8b"], "\(models)")
        let afterThinking = AnalysisPrompt.visibleText(from: "<think>想一想</think>\n回答")
        let stillThinking = AnalysisPrompt.visibleText(from: "<think>还在想")
        check("去掉思考过程标记", afterThinking == "回答" && stillThinking.isEmpty)
        let local = AIConfig(baseURL: "http://localhost:11434/v1/", model: "m", apiKey: "")
        let localModelsURL = local.endpoint("/models")?.absoluteString ?? ""
        check("接口地址拼接", localModelsURL == "http://localhost:11434/v1/models" && local.isLocal, localModelsURL)
        check("非本机接口的识别", AIConfig(baseURL: "https://api.example.com/v1", model: "m", apiKey: "k").isLocal == false)
        check("无效地址", AIConfig(baseURL: "localhost:11434", model: "m", apiKey: "").endpoint("/models") == nil)
        let block = AnalysisPrompt.dataBlock(quakes: [sample("1", magnitude: 5.5, place: "测试地点")], rangeLabel: "今日", sourceName: "测试", home: nil, includeDistance: true)
        check("给模型的数据不含位置距离（未设置位置时）", block.contains("5.5 级") && !block.contains("距用户所在位置"))
    }

    // MARK: 地名库

    private static func testPlaceParsing() {
        print("[地名库解析]")
        let china = [
            "11\t\t0\t北京市\t39.9028\t116.4011",
            "1101\t11\t1\t北京市\t39.9036\t116.3990",
            "110101\t1101\t2\t东城区\t39.9270\t116.4101",
            "110101001\t110101\t3\t东华门街道\t\t",
            "63\t\t0\t青海省\t36.6\t101.8",
            "6327\t63\t1\t玉树藏族自治州\t33.0\t97.0",
            "632722\t6327\t2\t杂多县\t32.8954\t95.2996",
        ].joined(separator: "\n")
        let world = "韩国\t首尔\tSeoul\t37.5660\t126.9784\t1\n新加坡\t新加坡\tSingapore\t1.2897\t103.8501\t1"
        let parsed = PlaceDirectory.parse(china: china, world: world)
        check("与上级同名的补齐条目不单独列出", parsed.places.count == 8, "实际 \(parsed.places.count)")
        let town = parsed.places.first { $0.name == "东华门街道" }
        check("完整路径（同名层级合并）", town?.path == "北京市 东城区 东华门街道", town?.path ?? "无")
        let townHasNoCoordinate = (town?.hasOwnCoordinate == false)
        let townFallbackMatches = (town?.fallbackLatitude == 39.9270) && (town?.fallbackName == "东城区")
        check("街道没有坐标时使用上级中心点", townHasNoCoordinate && townFallbackMatches)
        check("国名与城市同名时只写一次", parsed.places.contains { $0.path == "新加坡" })
        check("参考位置候选", parsed.anchors.count == 4, "实际 \(parsed.anchors.count)")

        let byName = PlaceDirectory.search("杂多", in: parsed.places, limit: 10)
        check("按中文名搜索", byName.first?.name == "杂多县")
        let byEnglish = PlaceDirectory.search("seoul", in: parsed.places, limit: 10)
        check("海外地点可用英文名搜索", byEnglish.first?.name == "首尔")
        let byTokens = PlaceDirectory.search("北京 东华门", in: parsed.places, limit: 10)
        check("多个关键字", byTokens.count == 1 && byTokens.first?.name == "东华门街道")
        check("空关键字不返回结果", PlaceDirectory.search("  ", in: parsed.places, limit: 10).isEmpty)

        let close = PlaceDirectory.hint(latitude: 32.90, longitude: 95.30, anchors: parsed.anchors)
        check("震中在县中心附近", close?.text == "青海省 玉树藏族自治州 杂多县 中心附近", close?.text ?? "无")
        let north = PlaceDirectory.hint(latitude: 33.40, longitude: 95.2996, anchors: parsed.anchors)
        check("参考位置的方位与距离", north?.text == "青海省 玉树藏族自治州 杂多县 以北约 60 公里", north?.text ?? "无")
        check("远离任何参考地点时不给出参考位置", PlaceDirectory.hint(latitude: -40, longitude: -100, anchors: parsed.anchors) == nil)
    }

    private static func testBundledPlaces() async {
        print("[内置地名库]")
        let count = await PlaceDirectory.shared.placeCount()
        check("内置地名数量在 4 万条以上", count > 40_000, "实际 \(count)")
        guard count > 0 else { return }

        let zaduo = await PlaceDirectory.shared.search("杂多县")
        check("能查到县：杂多县", zaduo.contains { $0.path == "青海省 玉树藏族自治州 杂多县" })
        let street = await PlaceDirectory.shared.search("中关村街道")
        check("能查到街道：中关村街道", street.contains { $0.path.hasSuffix("海淀区 中关村街道") }, street.first?.path ?? "无")
        let wanchai = await PlaceDirectory.shared.search("湾仔")
        check("能查到香港的地名：湾仔区", wanchai.contains { $0.path == "香港特别行政区 湾仔区" }, wanchai.first?.path ?? "无")
        let macau = await PlaceDirectory.shared.search("澳门")
        check("能查到澳门", macau.contains { $0.path == "澳门特别行政区" }, macau.first?.path ?? "无")
        let hualien = await PlaceDirectory.shared.search("花莲")
        check("能查到台湾省的地名：花莲县", hualien.contains { $0.path == "台湾省 花莲县" }, hualien.first?.path ?? "无")
        let seoul = await PlaceDirectory.shared.search("首尔")
        check("能查到海外首都：首尔", seoul.contains { $0.path == "韩国 首尔" })
        let tokyo = await PlaceDirectory.shared.search("tokyo")
        let jerusalem = await PlaceDirectory.shared.search("jerusalem")
        let tokyoListed = tokyo.contains { $0.kind == .overseas }
        let jerusalemListed = jerusalem.contains { $0.kind == .overseas }
        check("海外地点不含日本、以色列", !tokyoListed && !jerusalemListed)

        let hint = await PlaceDirectory.shared.hint(latitude: 32.54, longitude: 94.02)
        check("按经纬度给出参考位置", hint != nil, "无结果")
        if let hint { print("        （北纬 32.54°，东经 94.02°）→ \(hint.text)") }
    }

    // MARK: 联网

    private static func liveChecks() async {
        print("[联网检查：只报告结果]")
        do {
            let list = try await USGSProvider().fetch(range: .day)
            print("  USGS：成功，\(list.count) 条。最新一条：\(list.first.map { "\(Fmt.magnitude($0.magnitude)) 级 \($0.place)" } ?? "无")")
        } catch {
            print("  USGS：失败，\(Network.describe(error))")
        }
        do {
            let list = try await CENCProvider().fetch(range: .day)
            print("  中国地震台网：成功，\(list.count) 条。最新一条：\(list.first.map { "\(Fmt.magnitude($0.magnitude)) 级 \($0.place)" } ?? "无")")
        } catch {
            print("  中国地震台网：失败，\(Network.describe(error))（在中国大陆以外的网络环境下可能无法访问）")
        }
    }
}
