#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成应用内置的地名库（QuakeGlass/Resources/places_cn.tsv 和 places_world.tsv）。

数据来源：
  1. 国内省、市、县、乡镇（街道）四级行政区划名称，以及省市县三级的中心点坐标：
     AreaCity-JsSpider-StatsGov（https://github.com/xiangyuecn/AreaCity-JsSpider-StatsGov），MIT 许可。
     其坐标取自高德开放平台，为 GCJ-02 坐标系；本脚本把大陆地区的坐标换算为 WGS-84。
  2. 海外城市坐标：GeoNames（https://www.geonames.org/），CC BY 4.0 许可，
     通过 geonamescache 包里附带的数据文件读取。
  3. 海外地点的中文名称：tools/world_places.py（手工整理）。

用法：
  python3 tools/build_places.py <ok_data_level4.csv> <ok_geo.csv> <geonamescache 的 data 目录> <输出目录>
"""

import csv
import json
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import world_places  # noqa: E402

csv.field_size_limit(10 ** 9)

# ---------------------------------------------------------------------------
# GCJ-02 -> WGS-84
# ---------------------------------------------------------------------------

_A = 6378245.0
_EE = 0.00669342162296594323


def _transform_lat(x, y):
    ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * math.sqrt(abs(x))
    ret += (20.0 * math.sin(6.0 * x * math.pi) + 20.0 * math.sin(2.0 * x * math.pi)) * 2.0 / 3.0
    ret += (20.0 * math.sin(y * math.pi) + 40.0 * math.sin(y / 3.0 * math.pi)) * 2.0 / 3.0
    ret += (160.0 * math.sin(y / 12.0 * math.pi) + 320 * math.sin(y * math.pi / 30.0)) * 2.0 / 3.0
    return ret


def _transform_lon(x, y):
    ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * math.sqrt(abs(x))
    ret += (20.0 * math.sin(6.0 * x * math.pi) + 20.0 * math.sin(2.0 * x * math.pi)) * 2.0 / 3.0
    ret += (20.0 * math.sin(x * math.pi) + 40.0 * math.sin(x / 3.0 * math.pi)) * 2.0 / 3.0
    ret += (150.0 * math.sin(x / 12.0 * math.pi) + 300.0 * math.sin(x / 30.0 * math.pi)) * 2.0 / 3.0
    return ret


def wgs_to_gcj(lon, lat):
    dlat = _transform_lat(lon - 105.0, lat - 35.0)
    dlon = _transform_lon(lon - 105.0, lat - 35.0)
    radlat = lat / 180.0 * math.pi
    magic = math.sin(radlat)
    magic = 1 - _EE * magic * magic
    sqrtmagic = math.sqrt(magic)
    dlat = (dlat * 180.0) / ((_A * (1 - _EE)) / (magic * sqrtmagic) * math.pi)
    dlon = (dlon * 180.0) / (_A / sqrtmagic * math.cos(radlat) * math.pi)
    return lon + dlon, lat + dlat


def gcj_to_wgs(lon, lat):
    """迭代求逆，几次迭代后误差远小于 1 米。"""
    wlon, wlat = lon, lat
    for _ in range(6):
        glon, glat = wgs_to_gcj(wlon, wlat)
        wlon -= glon - lon
        wlat -= glat - lat
    return wlon, wlat


# ---------------------------------------------------------------------------
# 国内
# ---------------------------------------------------------------------------

# 台湾省各市县的中心点（市/县政府所在城区的近似位置，WGS-84）。
# 上游数据没有台湾各市县的坐标，这里手工补充，并在脚本里与 GeoNames 的数据交叉核对。
TAIWAN_CITY_COORDS = {
    "台北市": (25.04, 121.56, "Taipei"),
    "新北市": (25.01, 121.46, "Banqiao"),
    "桃园市": (24.99, 121.31, "Taoyuan"),
    "台中市": (24.15, 120.67, "Taichung"),
    "台南市": (22.99, 120.21, "Tainan"),
    "高雄市": (22.63, 120.30, "Kaohsiung"),
    "基隆市": (25.13, 121.74, "Keelung"),
    "新竹市": (24.81, 120.97, "Hsinchu"),
    "嘉义市": (23.48, 120.45, "Chiayi City"),
    "新竹县": (24.84, 121.01, "Zhubei"),
    "苗栗县": (24.56, 120.82, "Miaoli"),
    "彰化县": (24.08, 120.54, "Changhua"),
    "南投县": (23.91, 120.68, "Nantou"),
    "云林县": (23.71, 120.54, "Douliu"),
    "嘉义县": (23.46, 120.29, "Taibao"),
    "屏东县": (22.67, 120.49, "Pingtung"),
    "宜兰县": (24.76, 121.75, "Yilan"),
    "花莲县": (23.98, 121.61, "Hualien City"),
    "台东县": (22.76, 121.14, "Taitung City"),
    "澎湖县": (23.57, 119.58, "Magong"),
}


def haversine_km(lat1, lon1, lat2, lon2):
    r = 6371.0088
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def build_china(level4_csv, geo_csv, cities, out_path):
    # 1) 坐标
    centers = {}
    with open(geo_csv, encoding="utf-8-sig", newline="") as f:
        reader = csv.reader(f)
        header = next(reader)
        idx = {name: i for i, name in enumerate(header)}
        for row in reader:
            geo = row[idx["geo"]].strip()
            if not geo or geo.upper() == "EMPTY":
                continue
            lon_text, lat_text = geo.split()
            centers[row[idx["id"]]] = (float(lon_text), float(lat_text))

    # 2) 名称（四级）
    with open(level4_csv, encoding="utf-8-sig", newline="") as f:
        rows = list(csv.DictReader(f))

    by_id = {r["id"]: r for r in rows}
    out_rows = []
    stats = {"total": 0, "with_coord": 0, "towns": 0, "skipped": 0}

    for r in rows:
        pid = r["pid"]
        level = int(r["deep"])
        name = r["ext_name"].strip()
        rid = r["id"]
        if rid.startswith("91"):  # 上游自定义的“国外”占位条目
            stats["skipped"] += 1
            continue
        if not name or "\t" in name:
            stats["skipped"] += 1
            continue

        lat = lon = None
        province = rid[:2]
        if rid in centers:
            lon, lat = centers[rid]
            # 大陆地区由 GCJ-02 换算为 WGS-84；港澳台的坐标保持上游数值。
            if province not in ("71", "81", "82"):
                lon, lat = gcj_to_wgs(lon, lat)
        elif province == "71" and level == 1 and name in TAIWAN_CITY_COORDS:
            lat, lon, _ = TAIWAN_CITY_COORDS[name]

        if lat is not None and not (-90 <= lat <= 90 and -180 <= lon <= 180):
            raise SystemExit(f"坐标越界：{rid} {name} {lat} {lon}")

        stats["total"] += 1
        if lat is not None:
            stats["with_coord"] += 1
        if level == 3:
            stats["towns"] += 1

        out_rows.append((
            rid,
            pid if pid != "0" else "",
            str(level),
            name,
            "" if lat is None else f"{lat:.4f}",
            "" if lon is None else f"{lon:.4f}",
        ))

    # 核对：省市县三级里还有哪些没有坐标
    missing = [(r[0], r[3]) for r in out_rows if int(r[2]) <= 2 and not r[4]]
    missing_non_tw = [m for m in missing if not m[0].startswith("71")]
    print(f"[国内] 共 {stats['total']} 条，其中有坐标 {stats['with_coord']} 条，乡镇街道 {stats['towns']} 条，跳过 {stats['skipped']} 条")
    print(f"[国内] 省市县三级中缺坐标：{len(missing)} 条（台湾省的区、乡镇 {len(missing) - len(missing_non_tw)} 条；其他 {len(missing_non_tw)} 条）")
    if missing_non_tw:
        print("        其他缺坐标条目：", missing_non_tw[:30])

    # 核对：台湾各市县的手工坐标与 GeoNames 是否一致
    tw_cities = [c for c in cities.values() if c["countrycode"] == "TW"]
    for name, (lat, lon, english) in TAIWAN_CITY_COORDS.items():
        match = [c for c in tw_cities if c["name"] == english]
        if not match:
            print(f"[核对] 台湾 {name}：GeoNames 中未找到 {english}，无法交叉核对")
            continue
        c = max(match, key=lambda c: c["population"])
        d = haversine_km(lat, lon, c["latitude"], c["longitude"])
        flag = "" if d <= 8 else "  <-- 偏差较大，请检查"
        print(f"[核对] 台湾 {name}：与 GeoNames {english} 相距 {d:.1f} km{flag}")

    # 核对：GCJ-02 换算（北京市中心的偏移量应在几百米量级）
    lon_g, lat_g = centers["11"]
    lon_w, lat_w = gcj_to_wgs(lon_g, lat_g)
    print(f"[核对] 北京 GCJ-02 ({lat_g:.5f},{lon_g:.5f}) -> WGS-84 ({lat_w:.5f},{lon_w:.5f})，偏移 {haversine_km(lat_g, lon_g, lat_w, lon_w) * 1000:.0f} 米")

    with open(out_path, "w", encoding="utf-8", newline="\n") as f:
        for row in out_rows:
            f.write("\t".join(row) + "\n")
    print(f"[国内] 已写入 {out_path}（{os.path.getsize(out_path) / 1024:.0f} KB）")
    return by_id


# ---------------------------------------------------------------------------
# 海外
# ---------------------------------------------------------------------------

def has_cjk(text):
    return any("一" <= ch <= "鿿" for ch in text)


def find_city(cities, country_code, english):
    matches = [c for c in cities.values() if c["countrycode"] == country_code and c["name"] == english]
    if not matches:
        # 退一步：在别名里找
        matches = [c for c in cities.values() if c["countrycode"] == country_code and english in c.get("alternatenames", [])]
    if not matches:
        return None
    return max(matches, key=lambda c: c["population"])


def build_world(countries, cities, out_path):
    out_rows = []
    problems = []
    name_checks = []

    for code, (country_zh, capital_zh, override) in world_places.CAPITALS.items():
        if code in world_places.EXCLUDED:
            raise SystemExit(f"{code} 在排除名单里，却出现在首都表中")
        country = countries.get(code)
        if not country:
            problems.append(f"国家表里没有 {code}")
            continue
        english = override or country["capital"]
        city = find_city(cities, code, english)
        if not city:
            problems.append(f"{code} {country_zh} 首都 {capital_zh}（{english}）在城市表里找不到")
            continue
        out_rows.append((country_zh, capital_zh, city["name"], city["latitude"], city["longitude"], "1"))
        cjk = [a for a in city.get("alternatenames", []) if has_cjk(a)]
        name_checks.append((country_zh, capital_zh, city["name"], cjk))

    for code, country_zh, city_zh, english in world_places.IMPORTANT:
        if code in world_places.EXCLUDED:
            raise SystemExit(f"{code} 在排除名单里，却出现在重要城市表中")
        city = find_city(cities, code, english)
        if not city:
            problems.append(f"{code} {country_zh} {city_zh}（{english}）在城市表里找不到")
            continue
        out_rows.append((country_zh, city_zh, city["name"], city["latitude"], city["longitude"], "0"))
        cjk = [a for a in city.get("alternatenames", []) if has_cjk(a)]
        name_checks.append((country_zh, city_zh, city["name"], cjk))

    print(f"[海外] 首都 {sum(1 for r in out_rows if r[5] == '1')} 个，其他重要城市和地区 {sum(1 for r in out_rows if r[5] == '0')} 个")
    if problems:
        print("[海外] 需要处理的问题：")
        for p in problems:
            print("   -", p)

    # 中文名核对：手写的中文名是否出现在 GeoNames 的别名里（只作提示，别名表本身并不完整）
    unmatched = []
    for country_zh, zh, english, cjk in name_checks:
        core = zh.split("（")[0]
        candidates = set(cjk)
        ok = any(core == c or core in c or c in core for c in candidates)
        if not ok:
            unmatched.append((country_zh, zh, english, cjk[:6]))
    print(f"[核对] 中文名未在 GeoNames 别名中直接出现的有 {len(unmatched)} 个（需人工确认）：")
    for item in unmatched:
        print("   ", item)

    with open(out_path, "w", encoding="utf-8", newline="\n") as f:
        for country_zh, city_zh, english, lat, lon, is_capital in out_rows:
            f.write("\t".join([country_zh, city_zh, english, f"{lat:.4f}", f"{lon:.4f}", is_capital]) + "\n")
    print(f"[海外] 已写入 {out_path}（{len(out_rows)} 条）")
    return problems


def main():
    if len(sys.argv) != 5:
        raise SystemExit(__doc__)
    level4_csv, geo_csv, geonames_dir, out_dir = sys.argv[1:5]
    os.makedirs(out_dir, exist_ok=True)

    with open(os.path.join(geonames_dir, "countries.json"), encoding="utf-8") as f:
        countries = json.load(f)
    with open(os.path.join(geonames_dir, "cities500.json"), encoding="utf-8") as f:
        cities = json.load(f)

    build_china(level4_csv, geo_csv, cities, os.path.join(out_dir, "places_cn.tsv"))
    problems = build_world(countries, cities, os.path.join(out_dir, "places_world.tsv"))
    if problems:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
