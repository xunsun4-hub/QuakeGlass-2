#!/usr/bin/env python3
# 临时脚本（第三轮）：核对应用里要链接到的各机构网页是否存在。用完即删。
import datetime
import json
import re
import urllib.error
import urllib.request

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
now = datetime.datetime.now(datetime.timezone.utc)


def ago(days):
    return (now - datetime.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%S")


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "*/*"})
    with urllib.request.urlopen(request, timeout=45) as response:
        return response.status, response.geturl(), response.read().decode("utf-8", errors="replace")


def page(label, url, expect=None):
    try:
        status, final, text = get(url)
        title = re.search(r"<title[^>]*>(.*?)</title>", text, flags=re.S | re.I)
        found = "" if expect is None else f", 含“{expect}”: {expect in text}"
        print(f"## {label}: HTTP {status}, {len(text)} 字符{found}\n   {url}\n   最终地址 {final}\n   标题 {title.group(1).strip()[:90] if title else None}")
    except urllib.error.HTTPError as error:
        print(f"## {label}: HTTP 错误 {error.code}\n   {url}")
    except Exception as error:  # noqa: BLE001
        print(f"## {label}: 失败 {error}\n   {url}")


def first_id(url):
    _, _, text = get(url)
    for line in text.splitlines():
        if not line.startswith("#"):
            return line.split("|")[0].strip()
    return None


start = ago(3)
gfz = first_id(f"https://geofon.gfz.de/fdsnws/event/1/query?starttime={start}&minmagnitude=5&orderby=time&limit=1&format=text")
ingv = first_id(f"https://webservices.ingv.it/fdsnws/event/1/query?starttime={ago(10)}&minmagnitude=3&orderby=time&limit=1&format=text")
geonet = first_id(f"https://service.geonet.org.nz/fdsnws/event/1/query?starttime={start}&minmagnitude=4&orderby=time&format=text")
emsc = first_id(f"https://www.seismicportal.eu/fdsnws/event/1/query?starttime={start}&minmagnitude=5&orderby=time&limit=1&format=text")
_, _, ga_text = get("https://earthquakes.ga.gov.au/geoserver/earthquakes/wfs?service=WFS&request=getfeature&typeNames=earthquakes:earthquakes_seven_days&outputFormat=application/json&count=1")
ga = json.loads(ga_text)["features"][0]["properties"]["event_id"]
print("事件编号:", gfz, ingv, geonet, emsc, ga)

page("GFZ 事件页", f"https://geofon.gfz.de/eqinfo/event.php?id={gfz}", gfz)
page("GFZ 列表页", "https://geofon.gfz.de/eqinfo/list.php")
page("INGV 事件页", f"https://terremoti.ingv.it/event/{ingv}", ingv)
page("INGV 首页", "https://terremoti.ingv.it/")
page("GeoNet 事件页", f"https://www.geonet.org.nz/earthquake/{geonet}", geonet)
page("GeoNet 列表页", "https://www.geonet.org.nz/earthquake")
page("GA 事件页", f"https://earthquakes.ga.gov.au/event/{ga}", ga)
page("GA 首页", "https://earthquakes.ga.gov.au/")
page("EMSC 事件页（seismicportal）", f"https://www.seismicportal.eu/eventdetails.html?unid={emsc}", emsc)
page("EMSC 首页", "https://www.seismicportal.eu/")
page("BMKG 最近地震页", "https://www.bmkg.go.id/gempabumi/gempabumi-terkini")
page("BMKG 首页", "https://www.bmkg.go.id/")
page("香港天文台 地震信息页", "https://www.hko.gov.hk/sc/gts/equake/quake-info.htm")
page("香港天文台 开放数据说明", "https://www.hko.gov.hk/sc/weatherAPI/doc/files/HKO_Open_Data_API_Documentation_sc.pdf")
page("加拿大 首页", "https://www.earthquakescanada.nrcan.gc.ca/index-en.php")
