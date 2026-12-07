#!/usr/bin/env python3
# 临时脚本（第二轮）：GeoNet 的参数、澳大利亚 GA 的字段、BMKG 的完整一条。用完即删。
import datetime
import json
import urllib.error
import urllib.request

UA = "QuakeGlass/1.1 (macOS)"
now = datetime.datetime.now(datetime.timezone.utc)


def ago(days):
    return (now - datetime.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%S")


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "*/*"})
    with urllib.request.urlopen(request, timeout=45) as response:
        return response.status, response.read().decode("utf-8", errors="replace")


def show(label, url, lines=4, width=300):
    print(f"## {label}\n   {url}")
    try:
        status, text = get(url)
        print(f"   HTTP {status}, {len(text)} 字符, {len(text.splitlines())} 行")
        for line in text.splitlines()[:lines]:
            print("   |", line[:width])
        return text
    except urllib.error.HTTPError as error:
        print(f"   HTTP 错误 {error.code}: {error.read()[:300]!r}")
    except Exception as error:  # noqa: BLE001
        print(f"   失败: {error}")
    return None


base = "https://service.geonet.org.nz/fdsnws/event/1/query"
show("GeoNet 不带 limit", f"{base}?starttime={ago(3)}&minmagnitude=4&orderby=time&format=text")
show("GeoNet 不带 limit 和 orderby", f"{base}?starttime={ago(3)}&minmagnitude=4&format=text")
show("GeoNet 没有结果时", f"{base}?starttime={ago(1)}&minmagnitude=9.5&format=text")

ga = ("https://earthquakes.ga.gov.au/geoserver/earthquakes/wfs?service=WFS&request=getfeature"
      "&typeNames=earthquakes:earthquakes_seven_days&outputFormat=application/json")
text = show("澳大利亚 GA 七天", ga, lines=0)
if text:
    data = json.loads(text)
    features = data.get("features", [])
    print("   条数:", len(features))
    if features:
        print("   一条完整记录:", json.dumps(features[0], ensure_ascii=False)[:1800])
        mags = sorted(f["properties"].get("preferred_magnitude") or -9 for f in features)
        print("   震级范围:", mags[0], "~", mags[-1])

text = show("印尼 BMKG", "https://data.bmkg.go.id/DataMKG/TEWS/gempaterkini.json", lines=0)
if text:
    items = json.loads(text)["Infogempa"]["gempa"]
    print("   条数:", len(items))
    for item in items[:3]:
        print("   ", json.dumps(item, ensure_ascii=False))
    print("   方位用词:", sorted({w for item in items for w in item.get("Wilayah", "").split()[2:3]}))
