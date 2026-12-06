#!/bin/bash
# 双击：根据 design/tokens.json 生成 Web 与 App 的颜色、字号、间距、圆角、阴影。
# Terminal 双击时不读 .zshrc，所以先补 PATH。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
source "${ROOT}/mobile/scripts/_fir-shell-env.sh"
cd "$ROOT"

echo "生成设计令牌…"
node design/generate-tokens.mjs
echo "完成。Web 与 App 已按 design/tokens.json 更新。"

if [[ -t 0 ]]; then
  echo ""
  read -r -p "按回车关闭窗口…" _ || true
fi
