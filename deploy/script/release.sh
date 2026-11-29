#!/usr/bin/env bash
# 发布菜单：NAS、fir（仅 iOS）、提交并推到 GitHub。
#
#   ./deploy/script/release.sh            交互选择，直接回车等于全部
#   ./deploy/script/release.sh 1          全部
#   ./deploy/script/release.sh --nas      进入 NAS 菜单：快速发版，或只导出 tar
#   ./deploy/script/release.sh --fir
#   ./deploy/script/release.sh --git
#
# 全部的顺序：先提交已有改动，再构建镜像（网页上的提交号就是这次提交），
# 然后 NAS、fir。发版号和 App 构建号是打包时才写回的，最后再提交一次并推送。
# 这台 Mac 没有 Android SDK，fir 只发 iOS。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

# shellcheck source=/dev/null
source "${ROOT}/mobile/scripts/_fir-shell-env.sh"

fail() {
  echo "[release] ERROR: $*" >&2
  # 中途退出也要给三条结论：用户最想知道的是「哪些发了、哪些没发」，
  # 而不是往回翻几十行日志去还原。
  print_report
  exit 1
}

usage() {
  cat <<'EOF'
用法: ./deploy/script/release.sh [1|--all|2|--nas|3|--fir|4|--git]

  1  全部：提交、NAS、fir（iOS）、再提交发版号并推到 GitHub（默认）
  2  NAS：再选「快速发版」或「只导出 tar」
  3  只发布到 fir（iOS）
  4  只提交并推到 GitHub
EOF
}

apply_github_proxy() {
  local enabled host port
  enabled="$(scutil --proxy 2>/dev/null | awk '/HTTPSEnable/{print $3; exit}')"
  host="$(scutil --proxy 2>/dev/null | awk '/HTTPSProxy /{print $3; exit}')"
  port="$(scutil --proxy 2>/dev/null | awk '/HTTPSPort /{print $3; exit}')"
  if [[ "$enabled" == "1" && -n "$host" && -n "$port" ]]; then
    export https_proxy="http://${host}:${port}"
    export http_proxy="$https_proxy"
    export HTTPS_PROXY="$https_proxy"
    export HTTP_PROXY="$https_proxy"
    echo "[release] GitHub 走系统代理 ${https_proxy}"
  fi
}

dirty() {
  local out
  # git 本身失败时**绝不能**当成「工作区干净」：那会让 run_all 跳过提交、
  # 直接发版，留下「发了版但代码没提交」的状态。实测 `git status` 在
  # Xcode 许可证未同意时返回 69 且 stdout 为空，与「干净」无法区分。
  if ! out="$(git status --porcelain 2>&1)"; then
    # 报错信息里的人话提示，比原样抛一段 Xcode 条款有用。
    if printf '%s' "$out" | grep -q "have not agreed to the Xcode license"; then
      fail "$(git_unavailable_hint)"
    fi
    fail "git status 失败，无法判断工作区状态：${out}"
  fi
  [[ -n "$out" ]]
}

git_unavailable_hint() {
  cat <<'EOF'
Xcode 许可证未同意，git 现在无法工作（退出码 69、输出为空）。

这会让「工作区是干净的」变成一个假判断，进而跳过提交、直接发版，
所以这里直接中止，不做任何发布动作。

修一次即可（同一个终端里执行，按空格翻页后输入 agree）：
  sudo xcodebuild -license

或直接同意全文：
  sudo xcodebuild -license accept
EOF
}

# 三条最终状态。中途无论从哪退出都打，用户只需要看这一段。
REPORT_NAS="未执行"
REPORT_FIR="未执行"
REPORT_GIT="未执行"

print_report() {
  echo ""
  echo "========== 发布结果 =========="
  echo "  NAS : ${REPORT_NAS}"
  echo "  fir : ${REPORT_FIR}"
  echo "  Git : ${REPORT_GIT}"
  echo "=============================="
}

ask_message() {
  local message
  read -r -p "提交说明: " message
  [[ -n "$message" ]] || fail "提交说明不能为空"
  printf '%s' "$message"
}

commit_with() {
  local message="$1"
  if ! dirty; then
    echo "[release] 没有需要提交的改动。"
    return 0
  fi
  git add -A
  git commit -m "$message"
}

push_github() {
  apply_github_proxy
  command -v gh >/dev/null 2>&1 || fail "未找到 gh，无法向 GitHub 认证"
  local -a cmd=(git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push)
  if ! git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
    cmd+=(-u aiClaw HEAD)
  fi
  GIT_TERMINAL_PROMPT=0 "${cmd[@]}"
}

publish_nas() {
  echo "[release] 发布到 NAS…"
  # --quick 自身会 SSEH 到 NAS 加载镜像并重启，退出码为 0 才算真的发出去。
  if "${ROOT}/deploy/script/docker-export-for-nas.sh" --quick; then
    local build
    build="$(tr -d '[:space:]' < "${ROOT}/deploy/build.number" 2>/dev/null || echo '?')"
    REPORT_NAS="成功（服务端镜像 build=${build}，NAS 已重启）"
    return 0
  fi
  REPORT_NAS="失败（docker-export-for-nas 非零退出，NAS 未更新）"
  fail "NAS 发布失败，已中止"
}

# 发版前的环境预检。
#
# 为什么要有这一步：`run_all` 是「先提交、再发布」。如果 Docker 没开，
# 提交已经落盘、发布却当场退出，留下一个「已提交但没推送」的半完成状态——
# 换台机器或重建工作区就会丢。所以把可能失败的环境检查提到提交之前：
# 环境没准备好就一条命令都不执行，而不是做一半。
preflight_nas() {
  command -v docker >/dev/null 2>&1 || fail "未找到 docker。请先打开 Docker Desktop，它只用来构建镜像。"
  docker info >/dev/null 2>&1 || fail "Docker 未运行（本机 Mac 的 Docker Desktop）。先打开它，再重跑；不会提交任何东西。"
  # 快速发版把 tar 直接写到 NAS 挂载点；没挂载的话会在构建完成后才失败，白等一轮。
  # 与 docker-export-for-nas.sh 的 NAS_EXPORT_DIR 保持一致。
  local nas_dir="${AICLAW_NAS_EXPORT_DIR:-/Volumes/docker/aiclaw}"
  [[ -d "$nas_dir" ]] || fail "NAS 挂载目录不存在：${nas_dir}。先在 Finder 里连上 NAS，再重跑；不会提交任何东西。"
}

publish_nas_menu() {
  echo "[release] NAS：1 快速发版，2 只导出 tar"
  "${ROOT}/deploy/script/docker-export-for-nas.sh"
}

publish_fir() {
  local changelog="${1:-更新}"
  echo "[release] 发布到 fir（仅 iOS）…"
  (
    cd "${ROOT}/mobile"
    ./scripts/publish-fir.sh --ios --changelog "$changelog"
  )
}

# 发 fir 并**不因它失败而中断整个流程**：NAS 可能已经发成功了，
# 不该因为 App 这一侧的环境问题（许可证、证书）让后面的提交也做不了。
publish_fir_soft() {
  local changelog="$1"
  local rc=0
  publish_fir "$changelog" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    local app
    app="$(awk '/^version:/{print $2; exit}' "${ROOT}/mobile/pubspec.yaml")"
    REPORT_FIR="成功（iOS ${app}，已上传 fir）"
    return 0
  fi
  REPORT_FIR="未发布（publish-fir 退出码 ${rc}，原因见上方日志）"
  echo "[release] 注意：fir 没有发出去，但流程继续——下面的提交与推送照常进行。" >&2
  return 0
}

commit_and_push() {
  local message="$1"
  commit_with "$message"
  echo "[release] 推到 GitHub…"
  push_github
}

run_all() {
  local message=""
  # 先校验环境，再提交：否则 Docker 没开时只做完「提交」这一半。
  preflight_nas
  if dirty; then
    message="$(ask_message)"
    commit_with "$message"
  else
    echo "[release] 工作区是干净的，先发版，再提交发版号。"
    message="发版"
  fi
  publish_nas
  publish_fir_soft "$message"
  if dirty; then
    local build app
    build="$(tr -d '[:space:]' < "${ROOT}/deploy/build.number")"
    app="$(awk '/^version:/{print $2; exit}' "${ROOT}/mobile/pubspec.yaml")"
    commit_with "记录发版：服务 ${build}，App ${app}"
  fi
  echo "[release] 推到 GitHub…"
  if push_github; then
    local branch commit
    branch="$(git rev-parse --abbrev-ref HEAD)"
    commit="$(git rev-parse --short HEAD)"
    REPORT_GIT="已推送（${branch} @ ${commit}）"
  else
    REPORT_GIT="推送失败（本地已提交，远端未更新）"
    fail "推送 GitHub 失败"
  fi
}

choice="${1:-}"
case "$choice" in
  -h|--help) usage; exit 0 ;;
esac

if [[ -z "$choice" ]]; then
  echo "1) 全部：NAS、fir（iOS）、提交并推到 GitHub"
  echo "2) NAS：快速发版，或只导出 tar"
  echo "3) 只发布到 fir（iOS）"
  echo "4) 只提交并推到 GitHub"
  echo "0) 取消"
  read -r -p "请选择 [1-4，默认 1]: " choice
  choice="${choice:-1}"
fi

case "$choice" in
  1|--all) run_all ;;
  2|--nas) publish_nas_menu ;;
  3|--fir) publish_fir "更新" ;;
  4|--git)
    if dirty; then
      commit_and_push "$(ask_message)"
    else
      echo "[release] 没有需要提交的改动，只推送已有提交。"
      push_github
    fi
    ;;
  0) echo "[release] 已取消"; exit 0 ;;
  *) fail "无效选择: $choice" ;;
esac

echo "[release] 完成。"
# 只在「全部」流程打印三条状态：其余菜单只做一件事，不需要对照表。
if [[ "$choice" == "1" || "$choice" == "--all" ]]; then
  print_report
fi
