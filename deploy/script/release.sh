#!/usr/bin/env bash
# 发布菜单：NAS、fir（仅 iOS）、提交并推到 GitHub。
#
#   ./deploy/script/release.sh            菜单模式：一项跑完回到菜单，输入 0 / q 退出
#   ./deploy/script/release.sh 1          只做这一项，跑完即退出（脚本调用用这个）
#   ./deploy/script/release.sh --nas      进入 NAS 菜单：快速发版，或只导出 tar
#   ./deploy/script/release.sh --fir
#   ./deploy/script/release.sh --git
#
# 全部的顺序：先提交已有改动，再构建镜像（网页上的提交号就是这次提交），
# 然后 NAS、fir。发版号和 App 构建号是打包时才写回的，最后再提交一次并推送。
# 这台 Mac 没有 Android SDK，fir 只发 iOS。
set -euo pipefail

# 自己的绝对路径。菜单模式要用它把「这一项」交给子进程去跑（见文件末尾）。
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

# shellcheck source=/dev/null
source "${ROOT}/mobile/scripts/_fir-shell-env.sh"

fail() {
  echo "[release] ERROR: $*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
用法: ./deploy/script/release.sh [1|--all|2|--nas|3|--fir|4|--git]

不带参数时进入菜单：做完一项会回到菜单，可以直接接着做下一项，
输入 0 或 q 退出。带上下面的参数则只做那一项、做完就退出。

  1  全部：提交、NAS、fir（iOS）、再提交发版号并推到 GitHub（默认）
  2  NAS：再选「快速发版」或「只导出 tar」
  3  只发布到 fir（iOS）
  4  只提交并推到 GitHub
  0  取消 / 退出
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
REPORT_ALL="未完成"
REPORT_NAS="未执行"
REPORT_FIR="未执行"
REPORT_GIT="未执行"

print_report() {
  # 只在跨多处状态的流程里打（全部 / 只提交）；
  # 其余菜单只做一件事，多打两行「未执行」反而误导。
  [[ "${REPORT_ENABLED:-0}" == "1" ]] || return 0
  # 一律走 stderr：这些文本绝不会被 `$(...)` 捞去当参数用。
  {
    echo ""
    echo "========== 发布结果 =========="
    echo "  整体: ${REPORT_ALL}"
    echo "  NAS : ${REPORT_NAS}"
    echo "  fir : ${REPORT_FIR}"
    echo "  Git : ${REPORT_GIT}"
    echo "=============================="
  } >&2
}

# 挂在 EXIT 上而不是写在最后一行：中途 fail、被 Ctrl-C、set -e 触发
# 都会直接退出，写在末尾的报告就永远打不出来——而中途退出恰恰是最需要
# 知道「哪些发了、哪些没发」的时候。
REPORT_ENABLED=0
trap 'print_report' EXIT

ask_message() {
  local message
  # 必须把提示和错误都走 stderr：本函数在 `$(...)` 里调用，任何打到
  # stdout 的文字都会变成提交说明的一部分。（实测踩过：空说明时
  # 状态表被当成 commit message 提交了。）
  read -r -p "提交说明: " message >&2 || true
  [[ -n "$message" ]] || return 1
  printf '%s' "$message"
}

commit_with() {
  local message="$1"
  [[ -n "$message" ]] || fail "提交说明不能为空"
  if ! dirty; then
    echo "[release] 没有需要提交的改动。"
    return 0
  fi
  git add -A
  # git commit 在许可证阻断时也会失败且不输出，别让它静默通过。
  git commit -m "$message" || fail "git commit 失败，见上方 git 的输出"
}

push_github() {
  apply_github_proxy
  # 用 return 而不是 fail：fail 会 exit，而本函数在 `if push_github; then`
  # 的判定位置被调用，那里 exit 会让轨迹变得难追。return 由调用处处理。
  if ! command -v gh >/dev/null 2>&1; then
    echo "[release] ERROR: 未找到 gh，无法向 GitHub 认证" >&2
    return 1
  fi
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
  [[ -n "$message" ]] || fail "提交说明不能为空"
  commit_with "$message"
  echo "[release] 推到 GitHub…"
  push_github
  REPORT_GIT="已推送（$(git rev-parse --abbrev-ref HEAD) @ $(git rev-parse --short HEAD)）"
  REPORT_ALL="完成"
}

# 发版前先确认 git 真的能工作。
#
# `git status` 在使用者未同意 Xcode 许可证时返回 69 且 stdout 为空，
# 与「工作区干净」在输出上无法区分（见 `dirty`）。更糟的是
# `git commit` 也会失败而不报错，于是一路走到最后「看起来完成了」。
preflight_git() {
  command -v git >/dev/null 2>&1 || fail "未找到 git。"
  local out
  if ! out="$(git status --porcelain 2>&1)"; then
    if printf '%s' "$out" | grep -q "have not agreed to the Xcode license"; then
      fail "$(git_unavailable_hint)"
    fi
    fail "git 不可用：${out}"
  fi
}

run_all() {
  local message=""
  # 环境检查全部提到提交之前：否则 Docker / git 没准备好时只做完「提交」这一半。
  preflight_git
  preflight_nas
  if dirty; then
    # 不用 `$(ask_message)`：命令替换里 fail 的 exit 只退出子 shell，
    # 空说明会被当成提交信息一路用下去（实测把状态表当成了 commit message）。
    message="$(ask_message)" || fail "提交说明不能为空"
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
  local branch commit
  branch="$(git rev-parse --abbrev-ref HEAD)"
  if ! push_github; then
    REPORT_GIT="推送失败（本地已提交，远端未更新）"
    fail "推送 GitHub 失败"
  fi
  commit="$(git rev-parse --short HEAD)"
  REPORT_GIT="已推送（${branch} @ ${commit}）"
  REPORT_ALL="完成"
}

# ---- 单项执行 ----------------------------------------------------------------
#
# 这一段只负责「做一件事」，不负责循环。菜单模式会把选中的项交给一个新的
# 子进程（`"$SELF" "$choice"`）去跑，于是：
#   1. `fail` 的 `exit 1`、`set -e` 的中断、`trap ... EXIT` 打的发布报告，
#      都只结束**这一轮**，不会把菜单连同终端一起带走；
#   2. 跑完（成功或失败）菜单还在原地，可以直接接着输入下一项，
#      不用关掉终端窗口再双击一次。
run_one() {
  local choice="$1"
  case "$choice" in
    1|--all) REPORT_ENABLED=1; run_all ;;
    2|--nas) publish_nas_menu ;;
    3|--fir) publish_fir "更新" ;;
    4|--git)
      REPORT_ENABLED=1
      preflight_git
      local message=""
      if dirty; then
        message="$(ask_message)" || fail "提交说明不能为空"
        commit_and_push "$message"
      else
        echo "[release] 没有需要提交的改动，只推送已有提交。"
        push_github || fail "推送 GitHub 失败"
        REPORT_GIT="已推送（$(git rev-parse --abbrev-ref HEAD) @ $(git rev-parse --short HEAD)）"
        REPORT_ALL="完成"
      fi
      ;;
    *) fail "无效选择: $choice" ;;
  esac
}

print_menu() {
  echo "1) 全部：NAS、fir（iOS）、提交并推到 GitHub"
  echo "2) NAS：快速发版，或只导出 tar"
  echo "3) 只发布到 fir（iOS）"
  echo "4) 只提交并推到 GitHub"
  echo "0) 退出"
}

# ---- 入口 --------------------------------------------------------------------

choice="${1:-}"
case "$choice" in
  -h|--help) usage; exit 0 ;;
esac

# 带参数：只做那一项，做完退出。给脚本调用和习惯打 `release.sh 1` 的人保留。
if [[ -n "$choice" ]]; then
  run_one "$choice"
  echo "[release] 完成。"
  exit 0
fi

# 无参数（双击 .command 走这条）：菜单循环。
#
# 每一项都开子进程跑，原因见 `run_one` 上面那段注释：本轮怎么失败都不影响
# 菜单本身。`|| true` 是必需的——`set -e` 下子进程非零退出会结束整个脚本，
# 那正是我们要避免的「发一次版就得重开一次窗口」。
while :; do
  echo ""
  print_menu
  # 读不到输入（标准输入被关掉）时退出，避免死循环刷菜单。
  read -r -p "请选择 [1-4，0 退出]: " choice || break
  choice="${choice:-}"
  case "$choice" in
    ""|0|q|Q|quit|exit) echo "[release] 已退出。"; break ;;
  esac
  # 单次调用前把光标放到下一行的空行后面，两次输出之间留一点呼吸。
  echo ""
  "$SELF" "$choice" || true
  echo ""
  echo "[release] 这一项结束了，菜单还在，可以接着选。"
done
