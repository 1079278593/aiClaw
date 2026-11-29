#!/bin/bash
# 双击：NAS / fir / 提交到 GitHub
#
# 这个文件只做三件事：补齐 PATH、给脚本加可执行位、把控制权交给 release.sh。
# 菜单循环在 release.sh 里——做完一项会回到菜单，可以直接接着输入，
# 不用关掉窗口再双击一次；输入 0 退出。
#
# 不要用 `exec`：exec 会把当前进程替换掉，release.sh 一结束 Terminal 就
# 直接收起窗口，连最后的提示和报错都来不及看。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
source "${ROOT}/mobile/scripts/_fir-shell-env.sh"
chmod +x "${ROOT}/deploy/script/release.sh" \
  "${ROOT}/deploy/script/docker-export-for-nas.sh" \
  "${ROOT}/deploy/script/docker-nas-remote-deploy.sh" \
  "${ROOT}/mobile/scripts/publish-fir.sh"

# 交互式终端里才等按键：从 CI / 其它脚本调用时（标准输入不是终端）
# 立刻返回，不要挂在那里等一个永远不会来的回车。
if [[ -t 0 ]]; then
  "${ROOT}/deploy/script/release.sh" || true
  echo ""
  read -r -p "按回车关闭窗口…" _ || true
else
  "${ROOT}/deploy/script/release.sh"
fi
