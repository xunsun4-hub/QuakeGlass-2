#!/usr/bin/env python3
# 临时脚本：查看速报目录页面的表格结构、筛选参数与翻页方式。用完即删。
import re
import sys
import urllib.request

BASE = "https://data.earthquake.cn/datashare/"
PAGE = BASE + "report.shtml?PAGEID=earthquake_subao"
UA = "QuakeGlass/1.0 (macOS)"


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(request, timeout=60) as response:
        raw = response.read()
        return response.status, raw.decode("utf-8", errors="replace")


def rows_of(html):
    start = html.find('id="earthquake_subao_guid_catalog_data"')
    if start < 0:
        return []
    end = html.find("</table>", start)
    table = html[start:end]
    rows = re.findall(r"<tr\b.*?</tr>", table, flags=re.S | re.I)
    return rows


def cells_of(row):
    cells = re.findall(r"<t[dh]\b[^>]*>(.*?)</t[dh]>", row, flags=re.S | re.I)
    return [re.sub(r"<[^>]+>", "", c).replace("&nbsp;", " ").strip() for c in cells]


def summary(label, url):
    try:
        status, html = get(url)
    except Exception as error:  # noqa: BLE001
        print(f"## {label}: 失败 {error}")
        return None
    rows = rows_of(html)
    data = [cells_of(r) for r in rows]
    pages = re.search(r"当前第&nbsp;<b>(\d+)</b>&nbsp;页/共&nbsp;<b>(\d+)</b>", html)
    size = re.search(r"每页&nbsp;<b>(\d+)</b>", html)
    print(f"## {label}: HTTP {status}, {len(html)} 字符, 行数 {len(data)}, "
          f"页码 {pages.groups() if pages else None}, 每页 {size.group(1) if size else None}")
    for cells in data[:3]:
        print("   ", cells)
    if len(data) > 3:
        print("    …", data[-1])
    return html


html = summary("默认页面", PAGE)
if html is None:
    sys.exit(0)

rows = rows_of(html)
print("==== 表头行原文（截取 2500 字符）")
print(rows[0][:2500] if rows else "无")
print("==== 第一条数据行原文（截取 2500 字符）")
print(rows[1][:2500] if len(rows) > 1 else "无")
print("==== 表格后面的翻页区域（截取 1500 字符）")
index = html.find("cls-navigate-info")
print(re.sub(r"\s+", " ", html[index - 200:index + 1300]))

print("==== 脚本里与翻页、条件有关的代码")
for name in ("webresources/script/wabacus_api.js", "webresources/script/wabacus_system.js",
             "wxtmpfiles/js/reportconfigreportreport_earthquake_subaoxml.js"):
    try:
        _, js = get(BASE + name)
    except Exception as error:  # noqa: BLE001
        print(f"-- {name}: 失败 {error}")
        continue
    print(f"-- {name}: {len(js)} 字符")
    for match in re.finditer(r"PAGENO|PAGESIZE|PAGECOUNT|RECORDCOUNT", js):
        a, b = max(0, match.start() - 160), min(len(js), match.end() + 160)
        print("   ", re.sub(r"\s+", " ", js[a:b]))
    for fn in ("function navigateReportPage", "function searchReportData", "function getComponentUrl"):
        i = js.find(fn)
        if i >= 0:
            print("  >>", re.sub(r"\s+", " ", js[i:i + 1800]))

print("==== 试几种参数写法")
summary("日期条件 begtime/endtime", PAGE + "&begtime=2026-12-05&endtime=2026-12-07")
summary("震级条件 minM=5", PAGE + "&minM=5")
summary("第 2 页 catalog_PAGENO", PAGE + "&catalog_PAGENO=2")
summary("第 2 页 earthquake_subao_guid_catalog_PAGENO", PAGE + "&earthquake_subao_guid_catalog_PAGENO=2")
summary("每页 100 条 catalog_PAGESIZE", PAGE + "&catalog_PAGESIZE=100")
