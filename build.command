#!/bin/bash
# 在访达里双击这个文件，就会编译并打包出 DMG（需要已安装 Xcode 26.6 或更高版本）。
cd "$(dirname "$0")" || exit 1
if bash scripts/build_dmg.sh; then
  open build
else
  echo
  echo "没有成功，请看上面的错误信息。"
fi
echo
read -r -p "按回车键关闭窗口…" _
