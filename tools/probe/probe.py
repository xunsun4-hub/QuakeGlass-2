#!/usr/bin/env python3
# 临时脚本：实测候选数据源的接口是否可用、返回什么格式。用完即删。
import datetime
import urllib.error
import urllib.request

UA = "QuakeGlass/1.1 (macOS)"
now = datetime.datetime.now(datetime.timezone.utc)


def ago(days):
    return (now - datetime.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%S")


def show(label, url, lines=5, width=260):
    print(f"## {label}\n   {url}")
    request = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "*/*"})
    try:
        with urllib.request.urlopen(request, timeout=45) as response:
            raw = response.read()
            print(f"   HTTP {response.status}, {len(raw)} 字节, 类型 {response.headers.get('Content-Type')}")
            text = raw.decode("utf-8", errors="replace")
            for line in text.splitlines()[:lines]:
                print("   |", line[:width])
            print(f"   （共 {len(text.splitlines())} 行）")
    except urllib.error.HTTPError as error:
        print(f"   HTTP 错误 {error.code}: {error.read()[:200]!r}")
    except Exception as error:  # noqa: BLE001
        print(f"   失败: {error}")


def fdsn(base, days, minmag, extra=""):
    return (f"{base}?starttime={ago(days)}&minmagnitude={minmag}&orderby=time&limit=4&format=text{extra}")


show("EMSC 欧洲-地中海地震中心", fdsn("https://www.seismicportal.eu/fdsnws/event/1/query", 2, 4.5))
show("EMSC 没有结果时", "https://www.seismicportal.eu/fdsnws/event/1/query?starttime=" + ago(1) + "&minmagnitude=9.9&format=text")
show("GFZ GEOFON（新域名）", fdsn("https://geofon.gfz.de/fdsnws/event/1/query", 2, 4.5))
show("GFZ GEOFON（旧域名）", fdsn("https://geofon.gfz-potsdam.de/fdsnws/event/1/query", 2, 4.5))
show("GFZ 没有结果时", "https://geofon.gfz.de/fdsnws/event/1/query?starttime=" + ago(1) + "&minmagnitude=9.9&format=text")
show("INGV 意大利", fdsn("https://webservices.ingv.it/fdsnws/event/1/query", 10, 3.0))
show("GeoNet 新西兰", fdsn("https://service.geonet.org.nz/fdsnws/event/1/query", 5, 3.5))
show("加拿大 NRCan", fdsn("https://www.earthquakescanada.nrcan.gc.ca/fdsnws/event/1/query", 20, 3.0))
show("USGS FDSN（对照）", fdsn("https://earthquake.usgs.gov/fdsnws/event/1/query", 1, 4.5))
show("印尼 BMKG 最近 M5+", "https://data.bmkg.go.id/DataMKG/TEWS/gempaterkini.json", lines=14)
show("香港天文台 全球强震速报", "https://data.weather.gov.hk/weatherAPI/opendata/earthquake.php?dataType=qem&lang=sc", lines=3, width=700)
show("香港天文台 本地有感地震", "https://data.weather.gov.hk/weatherAPI/opendata/earthquake.php?dataType=feltearthquake&lang=sc", lines=3, width=700)
show("澳大利亚 GA", "https://earthquakes.ga.gov.au/geoserver/earthquakes/wfs?service=WFS&request=getfeature&typeNames=earthquakes:earthquakes_seven_days&outputFormat=application/json&count=2", lines=3, width=900)
show("土耳其 AFAD", "https://deprem.afad.gov.tr/apiv2/event/filter?start=" + ago(3) + "&end=" + ago(0) + "&minmag=4&limit=3&orderby=timedesc", lines=3, width=700)
