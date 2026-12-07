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
        testFDSN()
        testOtherAgencies()
        testMerger()
        testGeo()
        testFormatting()
        testRangesAndRegions()
        testRules()
        testSameEvent()
        testStats()
        testAI()
        testPlaceParsing()
        await testBundledPlaces()
        await liveChecks()

        print("== 逻辑检查：通过 \(passed) 项，失败 \(failures) 项 ==")
        return failures == 0
    }

    // MARK: 数据解析

    /// 按速报目录页面的真实结构写的样例：表头用 td，序号后面有一个隐藏的空单元格。
    private static func catalogHTML(rows: String, pager: String) -> String {
        let head = ["序号", "发震日期（北京时间）", "经度(°)", "纬度(°)", "震源深度(Km)", "震级(M)", "震中位置", "事件类型"]
            .map { "<td class='cls-data-th-list' width='10%' onmousedown=\"try{drag(this,'a','b');}catch(e){}\"><span class=\"resize_span\"><font width=\"3\">&nbsp;</font></span>\($0)</td>" }
            .joined()
        return """
        <html><body><script>var s = $(".cls-navigate-info").text();</script>
        <table class="cls-data-table" width="100%" pageid="earthquake_subao" id="earthquake_subao_guid_catalog_data" style="table-layout:fixed;"><tr  class='cls-data-tr-head-list'>\(head)</tr>\(rows)</table>
        \(pager)
        </body></html>
        """
    }

    private static func catalogRow(_ index: Int, _ cells: [String]) -> String {
        let body = cells
            .map { "<td  class='cls-data-td-list'  width='10%' align='center'><div style='' class='cls-data-content-list'>\($0)</div></td>" }
            .joined()
        return "<tr id=\"earthquake_subao_guid_catalog_tr_\(index)\" class=\"cls-data-tr-even\"><td  class='cls-data-td-list'  width='50px'; align='center'><div style='' class='cls-data-content-list'>\(index + 1)</div></td><td style='display:none' ></td>\(body)</tr>"
    }

    private static func testCENC() {
        print("[中国地震台网速报目录 页面解析]")
        let rows = [
            catalogRow(0, ["2026-12-05 06:15:55", "-179.45", "-21.95", "600", "6.4", "斐济群岛以南海域", "天然地震"]),
            catalogRow(1, ["2026-12-07 03:26:31", "90.73", "43.32", "10", "4.2", "新疆吐鲁番市鄯善县", "天然地震"]),
            catalogRow(2, ["不是时间", "100.00", "30.00", "10", "3.0", "格式不对的一行", "天然地震"]),
            catalogRow(3, ["2026-12-06 08:00:00", "112.50", "37.80", "", "3.1", "山西太原市某地", "塌陷"]),
        ].joined()
        let pager = "每页&nbsp;<b>500</b>&nbsp;条&nbsp;当前第&nbsp;<b>1</b>&nbsp;页/共&nbsp;<b>3</b>&nbsp;页&nbsp;"
        do {
            let page = try CENCProvider.parse(Data(catalogHTML(rows: rows, pager: pager).utf8))
            let list = page.quakes
            check("解析出 3 条有效记录（格式不对的一行被跳过）", list.count == 3, "实际 \(list.count)")
            check("读出总页数", page.pageCount == 3, "实际 \(page.pageCount)")
            if list.count == 3 {
                let first = list[0]
                check("按时间从新到旧排序", first.place == "新疆吐鲁番市鄯善县", first.place)
                // 北京时间 2026-12-07 03:26:31 即 UTC 2026-12-06 19:26:31。
                check("发震时刻按北京时间换算", first.time.timeIntervalSince1970 == 1_796_585_191, "\(first.time.timeIntervalSince1970)")
                check("经度、纬度没有取反（表格里经度在前）", near(first.longitude, 90.73, 1e-9) && near(first.latitude, 43.32, 1e-9))
                check("深度与震级", first.depthKm == 10 && near(first.magnitude, 4.2, 1e-9))
                check("记录编号", first.id == "cenc:20261207032631_43.32_90.73", first.id)
                check("事件类型", first.eventType == "天然地震" && first.nonNaturalType == nil)
                check("目录没有说明测定类型时不标注", first.status == .unknown)
                let second = list[1]
                check("没有深度时为空", second.depthKm == nil)
                check("非天然地震会被标出", second.nonNaturalType == "塌陷")
                let third = list[2]
                check("南纬、西经为负值", near(third.latitude, -21.95, 1e-9) && near(third.longitude, -179.45, 1e-9))
            }
        } catch {
            check("解析速报目录页面", false, "\(error)")
        }

        let emptyRow = "<tr id=\"earthquake_subao_guid_catalog_nodata_tr\" class=\"cls-data-tr-even\"><td  class='cls-data-td-list'  bgcolor='#ffffff' colspan='8'>无数据</td></tr>"
        let emptyPage = try? CENCProvider.parse(Data(catalogHTML(rows: emptyRow, pager: "").utf8))
        check("没有记录的页面：返回空列表而不是报错", emptyPage != nil && emptyPage?.quakes.isEmpty == true && emptyPage?.pageCount == 1)
        check("不是速报目录的页面：报错而不是崩溃", (try? CENCProvider.parse(Data("<html><body>404</body></html>".utf8))) == nil)
        let brokenRows = catalogRow(0, ["x", "y", "z", "", "", "", ""])
        check("记录全部无法识别时报错", (try? CENCProvider.parse(Data(catalogHTML(rows: brokenRows, pager: "").utf8))) == nil)
        check("去掉标签与转义字符", CENCProvider.plainText("<div> A&amp;B&nbsp;<b>c</b> </div>") == "A&B c")

        // 2026-12-06 19:30:00 UTC，即北京时间 12 月 7 日 03:30。
        let now = Date(timeIntervalSince1970: 1_796_585_400)
        let todayAddress = CENCProvider.requestURL(range: .today, now: now)?.absoluteString ?? ""
        check("“今日”的请求日期：前一天到后一天", todayAddress.contains("begtime=2026-12-06") && todayAddress.contains("endtime=2026-12-08"), todayAddress)
        let monthAddress = CENCProvider.requestURL(range: .month, now: now)?.absoluteString ?? ""
        check("“30 天”的请求日期", monthAddress.contains("begtime=2026-11-06") && monthAddress.contains("endtime=2026-12-08"), monthAddress)
        check("请求地址的其余参数", todayAddress.hasPrefix("https://data.earthquake.cn/datashare/report.shtml?PAGEID=earthquake_subao") && todayAddress.contains("catalog_PAGESIZE=500") && todayAddress.contains("minM=0"), todayAddress)
    }

    // MARK: 其他机构

    private static func testFDSN() {
        print("[FDSN 文本格式（EMSC、GFZ、INGV、GeoNet、NRCan）]")
        let emsc = """
        #EventID|Time|Latitude|Longitude|Depth/km|Author|Catalog|Contributor|ContributorID|MagType|Magnitude|MagAuthor|EventLocationName
        20261207_0000152|2026-12-07T13:12:15.62Z|-25.8490|-68.9880|120.0|GFZ|EMSC-RTS|GFZ|2100971|mw|5.0|GFZ|ATACAMA, CHILE
        20261207_0000148|2026-12-07T12:22:25.99Z|7.1229|126.5945|92.0|EMSC|EMSC-RTS|EMSC|2100964|mb|4.6|EMSC|MINDANAO, PHILIPPINES
        """
        let emscList = (try? FDSNProvider.parse(Data(emsc.utf8), source: .emsc)) ?? []
        check("EMSC：解析出 2 条", emscList.count == 2, "实际 \(emscList.count)")
        if let first = emscList.first {
            check("EMSC：UTC 时刻（带小数秒和 Z）", near(first.time.timeIntervalSince1970, 1796649135.62, 0.01), "\(first.time.timeIntervalSince1970)")
            check("EMSC：经纬度、深度、震级", near(first.latitude, -25.849, 1e-6) && near(first.longitude, -68.988, 1e-6) && first.depthKm == 120 && near(first.magnitude, 5.0, 1e-9))
            check("EMSC：编号、震级类型、地名", first.id == "emsc:20261207_0000152" && first.magnitudeType == "mw" && first.place == "ATACAMA, CHILE", first.id)
            check("EMSC：地区取逗号后的部分并统一大小写", RegionClassifier.region(for: first) == "Chile", RegionClassifier.region(for: first))
        }

        let ingv = """
        #EventID|Time|Latitude|Longitude|Depth/Km|Author|Catalog|Contributor|ContributorID|MagType|Magnitude|MagAuthor|EventLocationName|EventType
        48287822|2026-12-06T12:21:42.346000|-9.87891|154.202|74.2|SURVEY-INGV-A||||Mwp|5.6|--|Papua New Guinea [Sea]|earthquake
        """
        let ingvList = (try? FDSNProvider.parse(Data(ingv.utf8), source: .ingv)) ?? []
        check("INGV：列名大小写不同、时刻不带 Z 也能解析", ingvList.count == 1 && near(ingvList.first?.time.timeIntervalSince1970 ?? 0, 1796559702.346, 0.01) && ingvList.first?.depthKm == 74.2)
        check("INGV：事件类型与事件页面", ingvList.first?.eventType == "天然地震" && ingvList.first?.detailURL?.absoluteString == "https://terremoti.ingv.it/event/48287822")

        let geonet = """
        #EventID | Time | Latitude | Longitude | Depth/km | Author | Catalog | Contributor | ContributorID | MagType | Magnitude | MagAuthor | EventLocationName | EventType
        2026p919264|2026-12-07T03:00:27|-18.018|-178.323|571.2|GNS|GNS|GNS|2026p919264|mB|5.0|GNS|2025 km north-east of Cape Reinga|outside of network interest
        2026p915698|2026-12-05T19:22:32|-32.454|-177.156|33.0|GNS|GNS|GNS|2026p915698|Mw(mB)|4.2|GNS|700 km north-east of Te Araroa|earthquake
        """
        let geonetList = (try? FDSNProvider.parse(Data(geonet.utf8), source: .geonet)) ?? []
        check("GeoNet：列名带空格；不在台网关注范围内的远处地震被跳过", geonetList.count == 1 && geonetList.first?.id == "geonet:2026p915698", "\(geonetList.map(\.id))")
        check("GeoNet：时刻没有小数秒", near(geonetList.first?.time.timeIntervalSince1970 ?? 0, 1796498552.0, 0.01))

        let nrcan = """
        #EventID|Time|Latitude|Longitude|Depth/km|MagType|Magnitude|EventLocationName
        ca2026xztj|2026-12-04T16:59:32.000Z|52.0325|-114.6487|5|MLy|3.39|Suspected industry-related event, 9 km SE of Caroline, AB, felt/Événement lié à l'industrie soupçonné, 9 km SE de Caroline, AB, ressenti
        """
        let nrcanList = (try? FDSNProvider.parse(Data(nrcan.utf8), source: .nrcan)) ?? []
        check("NRCan：列较少也能解析", nrcanList.count == 1 && near(nrcanList.first?.time.timeIntervalSince1970 ?? 0, 1796403572.0, 0.01) && near(nrcanList.first?.magnitude ?? 0, 3.39, 1e-9))
        check("NRCan：只保留英文地名并标出疑似工业活动", nrcanList.first?.place == "9 km SE of Caroline, AB, felt" && nrcanList.first?.nonNaturalType == "疑似与工业活动有关", nrcanList.first?.place ?? "")

        check("没有记录（空内容）时返回空列表", ((try? FDSNProvider.parse(Data(), source: .gfz)) ?? [sample("x", magnitude: 1)]).isEmpty)
        check("不是 FDSN 文本时报错", (try? FDSNProvider.parse(Data("<html>error</html>".utf8), source: .gfz)) == nil)

        // 2026-12-06 19:30:00 UTC；“24 小时”的起点再提前一小时。
        let now = Date(timeIntervalSince1970: 1_796_585_400)
        let address = FDSNProvider.requestURL(endpoint: "https://geofon.gfz.de/fdsnws/event/1/query", minimumMagnitude: 4.5,
                                              supportsLimit: true, range: .day, now: now)?.absoluteString ?? ""
        check("请求地址", address.contains("starttime=2026-12-05T18:30:00") && address.contains("minmagnitude=4.5") && address.contains("format=text") && address.contains("limit=1000"), address)
        let noLimit = FDSNProvider.requestURL(endpoint: "https://service.geonet.org.nz/fdsnws/event/1/query", minimumMagnitude: 4.0,
                                              supportsLimit: false, range: .day, now: now)?.absoluteString ?? ""
        check("不支持 limit 的接口不带这个参数", !noLimit.contains("limit="), noLimit)
        check("时间解析拒绝不合法的写法", UTCTime.parse("2026-13-40T25:00:00") == nil && UTCTime.parse("昨天") == nil)
    }

    private static func testOtherAgencies() {
        print("[澳大利亚 GA、印尼 BMKG、香港天文台]")
        let ga = """
        {"type":"FeatureCollection","features":[
        {"type":"Feature","properties":{"depth":10,"description":"Offshore, 52 km NE of Seaforth, QLD, Australia","epicentral_time":"2026-12-03T12:21:26.969Z","evaluation_mode":"manual","evaluation_status":"reviewed","event_id":"ga2026xwubpf","latitude":-20.5761375427246,"longitude":149.322021484375,"origin_time":"2026-12-03T02:21:26.969Z","preferred_magnitude":5.32864437617711,"preferred_magnitude_type":"MLa05"}},
        {"type":"Feature","properties":{"depth":5,"description":"Small one","evaluation_mode":"automatic","event_id":"ga2","latitude":-30.0,"longitude":120.0,"origin_time":"2026-12-03T03:00:00.000Z","preferred_magnitude":2.1,"preferred_magnitude_type":"ML"}},
        {"type":"Feature","properties":{"depth":5,"description":"No magnitude","event_id":"ga3","latitude":-30.0,"longitude":120.0,"origin_time":"2026-12-03T04:00:00.000Z","preferred_magnitude":null}}
        ]}
        """
        let gaList = (try? GAProvider.parse(Data(ga.utf8))) ?? []
        check("GA：只保留有震级且达到下限的记录", gaList.count == 1, "实际 \(gaList.count)")
        if let first = gaList.first {
            check("GA：使用 UTC 的 origin_time，而不是当地时间", near(first.time.timeIntervalSince1970, 1796264486.969, 0.01), "\(first.time.timeIntervalSince1970)")
            check("GA：震级保留一位小数、测定类型、地区", near(first.magnitude, 5.3, 1e-9) && first.status == .reviewed && RegionClassifier.region(for: first) == "Australia")
        }

        let bmkg = """
        {"Infogempa":{"gempa":[{"Tanggal":"07 Des 2026","Jam":"00:33:58 WIB","DateTime":"2026-12-06T17:33:58+00:00","Coordinates":"-10.36,122.57","Lintang":"10.36 LS","Bujur":"122.57 BT","Magnitude":"5.3","Kedalaman":"28 km","Wilayah":"74 km BaratLaut ROTENDAO-NTT","Potensi":"Tidak berpotensi tsunami"}]}}
        """
        let bmkgList = (try? BMKGProvider.parse(Data(bmkg.utf8))) ?? []
        check("BMKG：解析出 1 条", bmkgList.count == 1)
        if let first = bmkgList.first {
            check("BMKG：时刻、经纬度、深度、震级", near(first.time.timeIntervalSince1970, 1796578438.0, 0.01) && near(first.latitude, -10.36, 1e-9) && near(first.longitude, 122.57, 1e-9) && first.depthKm == 28 && near(first.magnitude, 5.3, 1e-9))
            check("BMKG：地名改写成中文语序并保留原文", first.place == "ROTENDAO-NTT 西北方向 74 公里" && first.originalPlace == "74 km BaratLaut ROTENDAO-NTT", first.place)
        }
        check("BMKG：认不出的地名原样保留", BMKGProvider.localizedPlace("Laut Banda") == "Laut Banda")

        let hko = """
        {"lat":-56.13,"lon":-124.28,"mag":6.1,"region":"东太平洋海隆南部","ptime":"2026-12-05T13:49:00+08:00","updateTime":"2026-12-05T14:15:00+08:00"}
        """
        let hkoList = (try? HKOProvider.parse(Data(hko.utf8))) ?? []
        check("香港天文台：解析出 1 条，时刻按 +08:00 换算", hkoList.count == 1 && near(hkoList.first?.time.timeIntervalSince1970 ?? 0, 1796449740.0, 0.01))
        check("香港天文台：中文地名，没有深度", hkoList.first?.place == "东太平洋海隆南部" && hkoList.first?.depthKm == nil)
        check("香港天文台：没有速报（空对象）时返回空列表", ((try? HKOProvider.parse(Data("{}".utf8))) ?? [sample("x", magnitude: 1)]).isEmpty)
        check("每个来源都有对应的取数方式", QuakeSource.allCases.allSatisfy { ProviderFactory.provider(for: $0).source == $0 })
        check("来源选择的保存与读取", SourceSelection.parse("gfz, cenc,不存在") == [.cenc, .gfz] && SourceSelection.format([.gfz, .cenc]) == "cenc,gfz")
        check("默认启用四个全球来源", SourceSelection.parse(PrefDefault.enabledSources) == [.cenc, .usgs, .emsc, .gfz])
    }

    private static func testMerger() {
        print("[多个来源的合并]")
        let base = Date(timeIntervalSince1970: 1_796_585_191)
        let records = [
            sample("cenc:1", source: .cenc, magnitude: 4.2, latitude: 43.32, longitude: 90.73, place: "新疆吐鲁番市鄯善县", time: base),
            sample("usgs:1", source: .usgs, magnitude: 4.4, latitude: 43.40, longitude: 90.60, place: "x", time: base.addingTimeInterval(6)),
            sample("usgs:2", source: .usgs, magnitude: 4.5, latitude: 43.30, longitude: 90.70, place: "y", time: base.addingTimeInterval(20)),
            sample("emsc:1", source: .emsc, magnitude: 4.3, latitude: 43.30, longitude: 90.80, place: "z", time: base.addingTimeInterval(3)),
            sample("gfz:1", source: .gfz, magnitude: 4.3, latitude: 30.00, longitude: 103.00, place: "far", time: base.addingTimeInterval(5)),
        ]
        let merged = QuakeMerger.merge(records.shuffled())
        check("合并成 3 次地震", merged.count == 3, "实际 \(merged.count)")
        check("按时间从新到旧排列", merged.map(\.id) == ["usgs:2", "gfz:1", "cenc:1"], "\(merged.map(\.id))")
        if let main = merged.first(where: { $0.id == "cenc:1" }) {
            check("主记录取优先级最高的机构，其余挂在下面", main.source == .cenc && main.alternates.map(\.id) == ["usgs:1", "emsc:1"], "\(main.alternates.map(\.id))")
            check("同一机构的两条记录不合并，时刻更接近的那条配上", !main.alternates.contains { $0.id == "usgs:2" })
            check("来源标注与震级范围", main.sourceTag == "中国地震台网 +2" && main.magnitudeSpread == 4.2...4.4, main.sourceTag)
            check("各机构结果里主记录在最前", main.allSolutions.map(\.id) == ["cenc:1", "usgs:1", "emsc:1"] && main.allSolutions.allSatisfy { $0.alternates.isEmpty })
        } else {
            check("找到合并后的主记录", false)
        }
        let apart = [
            sample("a", source: .usgs, magnitude: 5.0, time: base),
            sample("b", source: .emsc, magnitude: 5.0, time: base.addingTimeInterval(120)),
            sample("c", source: .gfz, magnitude: 7.0, time: base.addingTimeInterval(2)),
        ]
        check("时刻相差太多或震级相差太大时不合并", QuakeMerger.merge(apart).count == 3)
        check("只有一个来源时原样返回", QuakeMerger.merge([records[0]]).first?.alternates.isEmpty == true)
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
        let sameDayNow = Date(timeIntervalSince1970: 1_796_605_200)      // 北京时间 12 月 7 日 09:00
        check("列表时刻：今天只写时分", Fmt.listTime(sameDayNow.addingTimeInterval(-3600), now: sameDayNow) == "08:00")
        check("列表时刻：其他日子带日期", Fmt.listTime(sameDayNow.addingTimeInterval(-10 * 3600), now: sameDayNow) == "12月6日 23:00")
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

    private static func testSameEvent() {
        print("[重复提醒的判断]")
        let time = Date(timeIntervalSince1970: 1_796_585_191)
        let close = QuakeStore.isSameEvent(time: time, latitude: 43.32, longitude: 90.73,
                                           asTime: time.addingTimeInterval(8), latitude: 43.40, longitude: 90.60)
        check("时刻差 8 秒、相距十几公里：同一次地震", close)
        let later = QuakeStore.isSameEvent(time: time, latitude: 43.32, longitude: 90.73,
                                           asTime: time.addingTimeInterval(600), latitude: 43.32, longitude: 90.73)
        check("同一地点但相隔 10 分钟：不是同一次", !later)
        let far = QuakeStore.isSameEvent(time: time, latitude: 43.32, longitude: 90.73,
                                         asTime: time.addingTimeInterval(5), latitude: 30.00, longitude: 103.00)
        check("时刻接近但相距上千公里：不是同一次", !far)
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
        let tickCount = hourly.timeTickPositions.count
        check("时间图的刻度数量适中", tickCount >= 3 && tickCount <= 7, "实际 \(tickCount)")
        check("刻度位置对应的文字", hourly.timeLabel(at: 0.5) == hourly.timeBins.first?.label && hourly.timeLabel(at: -1) == "")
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
        check("数据开头给出统计结果", block.contains("共有 1 次地震记录") && block.contains("5.0–5.9 1 次") && block.contains("国内地震：0 次"))
        let many = (0..<60).map { sample("m\($0)", source: .usgs, magnitude: 4.0 + Double($0) / 100.0, place: "P\($0)") }
        let manyBlock = AnalysisPrompt.dataBlock(quakes: many, rangeLabel: "今日", sourceName: "测试", home: nil, includeDistance: false)
        let listedRows = manyBlock.split(separator: "\n").filter { $0.contains(" | ") && !$0.hasPrefix("每行格式") }.count
        check("记录太多时只列出震级最大的 40 条", listedRows == 40 && manyBlock.contains("P59") && !manyBlock.contains("P0 |"), "列出 \(listedRows) 条")
        var mergedSample = sample("p", source: .cenc, magnitude: 5.0, place: "新疆某地")
        mergedSample.alternates = [sample("q", source: .usgs, magnitude: 5.2)]
        let mergedBlock = AnalysisPrompt.dataBlock(quakes: [mergedSample], rangeLabel: "今日", sourceName: "测试", home: nil, includeDistance: false)
        check("合并后的记录带上其他机构的震级", mergedBlock.contains("中国地震台网（USGS 5.2）") && mergedBlock.contains("国内地震：1 次"), mergedBlock)
        check("解读请求里写明这次地震", AnalysisPrompt.insightRequest(for: mergedSample).contains("新疆某地") && AnalysisPrompt.insightRequest(for: mergedSample).contains("USGS 5.2 级"))
        check("系统提示带上数据", AnalysisPrompt.systemTurn(data: "DATA").role == .system && AnalysisPrompt.systemTurn(data: "DATA").content.hasSuffix("DATA"))
        let filtered = AnalysisPrompt.dataBlock(quakes: [], rangeLabel: "今日", sourceName: "A、B", mergedSources: true, minMagnitude: 4.5, home: nil, includeDistance: false)
        check("数据里说明了合并与震级筛选", filtered.contains("已经合并成一条") && filtered.contains("只包含 4.5 级及以上") && filtered.contains("（没有记录）"))

        // 对话显示
        let markdown = ChatText.displayMarkdown("### 标题\n- 一\n* 二\n  - 三\n**加粗**开头\n*斜体*")
        check("标题改成加粗、列表符号统一", markdown == "**标题**\n• 一\n• 二\n  • 三\n**加粗**开头\n*斜体*", markdown)
        check("行内加粗转成样式文字", String(ChatText.attributed("这是**重点**").characters) == "这是重点")

        // 对话历史：只取一问一答紧挨着、已经完成的组，角色严格交替
        typealias Message = AssistantStore.Message
        var briefing = Message(role: .assistant, kind: .briefing(automatic: true))
        briefing.raw = "简报内容"
        var failed = Message(role: .assistant, kind: .chat)
        failed.raw = "半截"
        failed.errorText = "连接失败"
        let history: [Message] = [
            briefing,
            Message(role: .user, kind: .chat, raw: "问题一"),
            Message(role: .assistant, kind: .chat, raw: "<think>想</think>回答一"),
            Message(role: .user, kind: .chat, raw: "问题二"),
            failed,
            Message(role: .user, kind: .chat, raw: "问题三"),
            Message(role: .assistant, kind: .insight(quakeID: "x", title: "t", automatic: false), raw: "解读三"),
            Message(role: .assistant, kind: .insight(quakeID: "y", title: "t", automatic: true), raw: "自动解读"),
        ]
        let turns = AssistantStore.historyTurns(from: history, pairLimit: 3)
        check("历史只含完成的问答，去掉思考过程", turns.map(\.content) == ["问题一", "回答一", "问题三", "解读三"], "\(turns.map(\.content))")
        check("历史里用户与模型交替出现", turns.enumerated().allSatisfy { $0.element.role == ($0.offset % 2 == 0 ? .user : .assistant) })
        check("历史条数有上限", AssistantStore.historyTurns(from: history, pairLimit: 1).map(\.content) == ["问题三", "解读三"])

        // 每日简报的时间：北京时间 7 点以后、当天还没生成过
        let beforeSeven = Date(timeIntervalSince1970: 1_796_585_400)   // 北京时间 12 月 7 日 03:30
        let afterSeven = Date(timeIntervalSince1970: 1_796_605_200)    // 北京时间 12 月 7 日 09:00
        check("7 点以前不生成简报", !AssistantStore.shouldGenerateBriefing(now: beforeSeven, lastDay: nil))
        check("7 点以后生成当天的简报", AssistantStore.shouldGenerateBriefing(now: afterSeven, lastDay: nil) && AssistantStore.shouldGenerateBriefing(now: afterSeven, lastDay: "2026-12-06"))
        check("同一天只生成一次", !AssistantStore.shouldGenerateBriefing(now: afterSeven, lastDay: "2026-12-07"))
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
        var all: [Earthquake] = []
        for source in QuakeSource.allCases {
            do {
                let result = try await ProviderFactory.provider(for: source).fetch(range: .day)
                all.append(contentsOf: result.quakes)
                let latest = result.quakes.first.map { "\(Fmt.fullTime.string(from: $0.time)) \(Fmt.magnitude($0.magnitude)) 级 \($0.place)" } ?? "无"
                print("  \(source.shortName)：成功，\(result.quakes.count) 条。最新一条：\(latest)")
                if let note = result.note { print("    提示：\(note)") }
            } catch {
                print("  \(source.shortName)：失败，\(Network.describe(error))")
            }
        }
        let cutoff = Date().addingTimeInterval(-86_400)
        let recent = all.filter { $0.time >= cutoff }
        let merged = QuakeMerger.merge(recent)
        let shared = merged.filter { !$0.alternates.isEmpty }
        print("  最近 24 小时：各来源共 \(recent.count) 条记录，合并后 \(merged.count) 次地震，其中 \(shared.count) 次有多家机构的结果。")
        for quake in shared.prefix(3) {
            let detail = quake.allSolutions.map { "\($0.source.shortName) \(Fmt.magnitude($0.magnitude))" }.joined(separator: "，")
            print("    \(Fmt.fullTime.string(from: quake.time)) \(quake.place)：\(detail)")
        }

        // 本机 11434 端口上如果有兼容 OpenAI 格式的模型服务（例如 Ollama），顺便检查能否连上。
        // 自动构建时会启动一个模拟服务，并设置 QUAKEGLASS_EXPECT_AI=1 要求这一项必须通过。
        let expectAI = ProcessInfo.processInfo.environment["QUAKEGLASS_EXPECT_AI"] == "1"
        var config = AIConfig(baseURL: PrefDefault.aiBaseURL, model: "", apiKey: "")
        do {
            let models = try await AIClient.listModels(config: config)
            print("  本机模型接口：可以连接，模型 \(models.prefix(5).joined(separator: "、"))")
            if let first = models.first {
                config.model = first
                var answer = ""
                let turns = [AnalysisPrompt.systemTurn(data: "（没有记录）"), ChatTurn(role: .user, content: "请只回答两个字：收到")]
                for try await piece in AIClient.streamChat(config: config, turns: turns) {
                    answer += piece
                    if answer.count > 400 { break }
                }
                let visible = AnalysisPrompt.visibleText(from: answer)
                print("  本机模型接口：流式回答正常，内容开头：\(visible.prefix(60))")
                if expectAI { check("本机模型接口：流式回答不为空", !visible.isEmpty) }
            } else if expectAI {
                check("本机模型接口：模型列表不为空", false)
            }
        } catch {
            print("  本机模型接口：没有连上（\(AIClient.describe(error, config: config))）。没有运行 Ollama 时这是正常的。")
            if expectAI { check("本机模型接口：可以连接", false) }
        }
    }
}
