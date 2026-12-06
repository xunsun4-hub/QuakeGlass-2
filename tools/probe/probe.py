#!/usr/bin/env python3
# 临时脚本：确认速报目录页面的压缩、翻页、每页条数和空结果的样子。用完即删。
import gzip
import re
import socket
import ssl
import subprocess
import urllib.request

BASE = "https://data.earthquake.cn/datashare/"
PAGE = BASE + "report.shtml?PAGEID=earthquake_subao"
UA = "QuakeGlass/1.0 (macOS)"


def fetch(url, extra=None):
    headers = {"User-Agent": UA}
    headers.update(extra or {})
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=60) as response:
        raw = response.read()
        encoding = response.headers.get("Content-Encoding")
        wire = len(raw)
        if encoding == "gzip":
            raw = gzip.decompress(raw)
        return response.status, encoding, wire, raw.decode("utf-8", errors="replace")


def rows_of(html):
    start = html.find('id="earthquake_subao_guid_catalog_data"')
    if start < 0:
        return None
    end = html.find("</table>", start)
    return re.findall(r"<tr\b.*?</tr>", html[start:end], flags=re.S | re.I)


def cells_of(row):
    cells = re.findall(r"<t[dh]\b[^>]*>(.*?)</t[dh]>", row, flags=re.S | re.I)
    return [re.sub(r"<[^>]+>", "", c).replace("&nbsp;", " ").strip() for c in cells]


def summary(label, url, extra=None, show_raw=False):
    try:
        status, encoding, wire, html = fetch(url, extra)
    except Exception as error:  # noqa: BLE001
        print(f"## {label}: 失败 {error}")
        return None
    rows = rows_of(html)
    pages = re.search(r"当前第&nbsp;<b>(\d+)</b>&nbsp;页/共&nbsp;<b>(\d+)</b>", html)
    size = re.search(r"每页&nbsp;<b>(\d+)</b>", html)
    info = html.find("cls-navigate-info")
    info_text = re.sub(r"<[^>]+>", " ", html[info:info + 400]) if info >= 0 else ""
    info_text = re.sub(r"(&nbsp;|\s)+", " ", info_text)[:160]
    count = None if rows is None else len(rows) - 1
    print(f"## {label}: HTTP {status}, 压缩 {encoding}, 传输 {wire} 字节, 解压后 {len(html)} 字符, "
          f"数据行 {count}, 页码 {pages.groups() if pages else None}, 每页 {size.group(1) if size else None}")
    print(f"   翻页信息: {info_text}")
    if rows:
        data = [cells_of(r) for r in rows[1:]]
        if data:
            print("   首行", data[0])
            print("   末行", data[-1])
        if show_raw:
            for row in rows[:3]:
                print("   原文:", re.sub(r"\s+", " ", row)[:900])
    return html


print("==== TLS")
try:
    context = ssl.create_default_context()
    with socket.create_connection(("data.earthquake.cn", 443), timeout=30) as sock:
        with context.wrap_socket(sock, server_hostname="data.earthquake.cn") as tls:
            print("data.earthquake.cn:", tls.version(), tls.cipher())
            cert = tls.getpeercert()
            print("  有效期", cert.get("notBefore"), "→", cert.get("notAfter"))
            print("  颁发者", cert.get("issuer"))
except Exception as error:  # noqa: BLE001
    print("data.earthquake.cn TLS 失败:", error)
for host in ("news.ceic.ac.cn",):
    command = (f"echo | openssl s_client -connect {host}:443 -servername {host} 2>/dev/null "
               "| openssl x509 -noout -subject -issuer -dates 2>&1")
    print(host, "证书:")
    print(subprocess.run(command, shell=True, capture_output=True, text=True).stdout)

print("==== robots.txt")
try:
    _, _, _, robots = fetch("https://data.earthquake.cn/robots.txt")
    print(robots[:800])
except Exception as error:  # noqa: BLE001
    print("没有取到:", error)

print("==== 压缩")
summary("默认页面（请求 gzip）", PAGE, {"Accept-Encoding": "gzip"})

print("==== 每页条数与震级下限")
window = "&begtime=2026-11-07&endtime=2026-12-08"
summary("minM=0, 每页 100", PAGE + window + "&minM=0&catalog_PAGESIZE=100")
summary("minM=0, 每页 200", PAGE + window + "&minM=0&catalog_PAGESIZE=200")
summary("minM=0, 每页 500", PAGE + window + "&minM=0&catalog_PAGESIZE=500")

print("==== 翻页")
summary("每页 20, 第 2 页（带总页数与总条数）",
        PAGE + window + "&minM=3&catalog_PAGENO=2&catalog_PAGECOUNT=5&catalog_RECORDCOUNT=88")
summary("每页 50, 第 1 页", PAGE + window + "&minM=3&catalog_PAGESIZE=50")
summary("每页 50, 第 2 页（带总页数与总条数）",
        PAGE + window + "&minM=3&catalog_PAGESIZE=50&catalog_PAGENO=2&catalog_PAGECOUNT=2&catalog_RECORDCOUNT=88")

print("==== 没有记录时的样子")
summary("minM=9.5", PAGE + window + "&minM=9.5", show_raw=True)

print("==== 只取报表部分（如果支持）")
_, _, _, js = fetch(BASE + "webresources/script/wabacus_system.js")
for key in ("WX_ISAJAXLOAD", "refreshComponentGuid=", "WX_ISREFRESH"):
    for match in list(re.finditer(re.escape(key), js))[:2]:
        a, b = max(0, match.start() - 200), min(len(js), match.end() + 200)
        print("   ", key, "::", re.sub(r"\s+", " ", js[a:b]))
html = summary("WX_ISAJAXLOAD=true", PAGE + "&begtime=2026-12-05&endtime=2026-12-08"
               "&refreshComponentGuid=earthquake_subao_guid_catalog&WX_ISAJAXLOAD=true")
if html:
    print("   开头:", re.sub(r"\s+", " ", html[:400]))
