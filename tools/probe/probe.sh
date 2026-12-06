#!/bin/bash
# 临时脚本：查看数据源页面的原始结构，用来编写解析代码。用完即删。
set -u
URL="https://data.earthquake.cn/datashare/report.shtml?PAGEID=earthquake_subao"
UA="QuakeGlass/1.0 (macOS)"
curl -sS -L -m 60 -A "$UA" -D /tmp/h.txt -o /tmp/p.html \
  -w "HTTP %{http_code} size=%{size_download} time=%{time_total}s tls=%{ssl_verify_result} ver=%{http_version} final=%{url_effective}\n" "$URL"
echo "---- headers"; cat /tmp/h.txt
echo "---- file"; file /tmp/p.html; wc -c /tmp/p.html; wc -l /tmp/p.html
echo "---- charset"; grep -o -i 'charset=[^"> ;]*' /tmp/p.html | sort | uniq -c
echo "---- scripts"; grep -o -i '<script[^>]*src=[^>]*>' /tmp/p.html | head -40
echo "---- forms"; grep -o -i '<form[^>]*>' /tmp/p.html | head
echo "---- inputs"; grep -o -i '<input[^>]*>' /tmp/p.html | cut -c1-300 | head -60
echo "---- tr count"; grep -o -i '<tr' /tmp/p.html | wc -l
echo "---- keyword lines (trimmed)"
grep -n -i -E 'PAGENO|pagecount|recordcount|下一页|尾页|navigate|共[0-9 ]*页|每页|refreshComponent|wx_|ajax' /tmp/p.html | cut -c1-400 | head -80
echo "---- context around header"
LINE=$(grep -n '发震' /tmp/p.html | head -1 | cut -d: -f1)
echo "header line: $LINE"
if [ -n "$LINE" ]; then
  START=$((LINE > 15 ? LINE - 15 : 1))
  sed -n "${START},$((LINE + 70))p" /tmp/p.html | cut -c1-600
fi
echo "---- tail of page"
tail -n 60 /tmp/p.html | cut -c1-500
