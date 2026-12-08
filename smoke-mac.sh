#!/usr/bin/env bash
# macOS .app 渲染冒烟（package-mac.sh --smoke 调用它，也可单独跑）
#
# 用法：smoke-mac.sh <X.app> [--seconds N] [--env K=V]... [--strict] [--arch x86_64] [--no-screencapture]
#   --arch x86_64       用 arch -x86_64 启动 universal 包的 x86_64 切片（Apple 芯片上走 Rosetta）
#   --no-screencapture  不截窗口，只用游戏自截（模拟没有屏幕录制权限的机器，测 ZAN_SMOKE_SHOT 兜底）
#
# 判据（逐级）：
#   0. 静态（仅旧引擎）：.app 里带 libzan_gui.dylib 时，exe 不得定义 zanrt_gui.o 垫片符号。
#      2026-12 新引擎已删除该驱动，不再分发 dylib，这一级自动跳过。
#   1. 进程 N 秒内不崩（提前退出且退出码非 0 = 失败；退出码 0 且留下了截图 = 截完自行退出，正常）
#   2. 有属于该进程、在屏幕上、尺寸 > 1 的普通窗口（CGWindowList，不需要屏幕录制权限）
#   3. 画面非空白（lib/blank-check.py：主色占比 < 98.5% 且颜色数 > 3）。截图来源：
#      a. 【首选】screencapture -l <窗口号>：截真实窗口，能证明窗口确实呈现了画面。
#         需要运行本脚本的终端有「屏幕录制」权限（系统设置 → 隐私与安全性 → 屏幕录制）。
#         窗口截图若为空白，直接判失败（即使游戏自己写的截图正常）。
#      b. 【无权限时的兜底】游戏侧约定 ZAN_SMOKE_SHOT：本脚本总会设置
#         ZAN_SMOKE=1、ZAN_SMOKE_SHOT=<目录>/smoke.zpx。游戏读到它时，在正常运行约 2 秒（≥60 帧）后，
#         把一帧真实画面离屏渲染进 Canvas，用 Canvas.WritePixels 写成 ZPX1（Kit.Snap.BeginOff/EndOff 即此），
#         然后可以自行退出（退出码 0）。只能证明绘制管线正常，不能证明窗口呈现；README 有示例代码。
#         （旧约定的窗口截图 Snap.Window 随 zan_gui 驱动删除已失效。）
#      c. --env 传游戏已有的截图开关，值里的 {SHOTDIR} 替换为截图目录（PNG / BMP / ZPX1 均可）。
# 退出码：0 = 渲染已验证；1 = 失败（崩溃 / 无窗口 / 截图空白）；
#         3 = 窗口正常但没拿到任何截图，画面未验证（--strict 时当失败，退出码 1）；
#         4 = 屏幕锁定，无法验证窗口与画面（--strict 时当失败）
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

APP=""; SECS=15; STRICT=0; ENVS=(); RUNARCH=""; NOCAP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --seconds) SECS="$2"; shift 2 ;;
    --env) ENVS+=("$2"); shift 2 ;;
    --strict) STRICT=1; shift ;;
    --arch) RUNARCH="$2"; shift 2 ;;
    --no-screencapture) NOCAP=1; shift ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    -*) die "未知参数 $1" ;;
    *) APP="$1"; shift ;;
  esac
done
[ -d "$APP/Contents/MacOS" ] || die "不是 .app：$APP"
APP="$(cd "$APP" && pwd)"
EXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
PROBE="$RELEASE_DIR/lib/winprobe.swift"
# 0. 静态判据（仅旧引擎：驱动以 dylib 分发时）：exe 不得自带 zanrt_gui.o 垫片符号
if [ -f "$APP/Contents/MacOS/libzan_gui.dylib" ]; then
  ( check_no_gui_shim "$APP/Contents/MacOS/$EXE" ) || { printf '\033[31m[release] 冒烟失败：\033[0m垫片符号检查未通过\n' >&2; exit 1; }
fi
fin() {  # fin <码> <信息>
  local code="$1"; shift
  case "$code" in
    0) log "冒烟：$*" ;;
    3|4) warn "冒烟：$*"; [ "$STRICT" = 0 ] || code=1 ;;
    *) printf '\033[31m[release] 冒烟失败：\033[0m%s\n' "$*" >&2 ;;
  esac
  exit "$code"
}

SW="$(mktemp -d "${TMPDIR:-/tmp}/zan-smoke.XXXXXX")"
SHOTDIR="$SW/shots"; mkdir -p "$SHOTDIR" "$SW/cwd"
trap '[ -n "${PID:-}" ] && kill "$PID" 2>/dev/null; rm -rf "$SW"' EXIT

LOCKED="$(swift "$PROBE" lock 2>/dev/null | sed -n 's/^locked=//p')"
[ "$LOCKED" = 1 ] && log "屏幕处于锁定状态：只能检查进程存活，窗口与画面无法验证"

ENV_ARGS=("ZAN_SMOKE=1" "ZAN_SMOKE_SHOT=$SHOTDIR/smoke.zpx")
for e in ${ENVS[@]+"${ENVS[@]}"}; do ENV_ARGS+=("${e//\{SHOTDIR\}/$SHOTDIR}"); done
log "冒烟运行 ${SECS}s：$EXE（空目录启动，避免 cwd 里的同名 dylib 被加载）"
LAUNCH=("$APP/Contents/MacOS/$EXE")
[ -z "$RUNARCH" ] || LAUNCH=(arch "-$RUNARCH" "$APP/Contents/MacOS/$EXE")
( cd "$SW/cwd" && exec env "${ENV_ARGS[@]}" "${LAUNCH[@]}" >"$SW/log" 2>&1 ) &
PID=$!

WIN=""; EXITED=""; RC=0; CAP_TRIED=0; CAP_OK=0; WINSHOTS=()
capture() {  # 截一张真实窗口；需要屏幕录制权限，没有就静默失败
  local f="$SW/win-$1.png"
  [ "$NOCAP" = 0 ] || return 0
  CAP_TRIED=1
  if screencapture -x -o -l "${WIN%% *}" "$f" 2>/dev/null && [ -s "$f" ]; then
    CAP_OK=1; WINSHOTS+=("$f")
  fi
}
HALF=$(( (SECS + 1) / 2 )); FIRSTCAP=-1
for i in $(seq 1 "$SECS"); do
  sleep 1
  if ! kill -0 "$PID" 2>/dev/null; then
    wait "$PID" && RC=0 || RC=$?
    EXITED=1; PID=""; break
  fi
  # 窗口出现后的下一秒、中途、结束前各截一次（避开启动瞬间的空帧；
  # 实现了 ZAN_SMOKE_SHOT 的游戏约 2 秒就自行退出，所以第一张要早）
  if [ -n "$WIN" ] && { [ "$i" = "$FIRSTCAP" ] || [ "$i" = "$HALF" ] || [ "$i" = "$SECS" ]; }; then capture "$i"; fi
  if [ -z "$WIN" ] && [ "$LOCKED" != 1 ]; then
    WIN="$(swift "$PROBE" "$PID" 2>/dev/null | head -1 || true)"
    [ -z "$WIN" ] || FIRSTCAP=$((i + 1))
  fi
done
[ -n "$PID" ] && { kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""; }

GAMESHOTS=()
while IFS= read -r f; do GAMESHOTS+=("$f"); done < <(find "$SHOTDIR" -type f \( -name '*.png' -o -name '*.zpx' -o -name '*.bmp' \) -size +0 | sort)
NSHOT=$(( ${#WINSHOTS[@]} + ${#GAMESHOTS[@]} ))

if [ -n "$EXITED" ] && [ "$RC" -ne 0 ]; then
  tail -20 "$SW/log" >&2
  fin 1 "程序在 ${SECS}s 内异常退出（退出码 $RC）"
fi
if [ -n "$EXITED" ] && [ "$NSHOT" -eq 0 ]; then
  tail -20 "$SW/log" >&2
  fin 1 "程序在 ${SECS}s 内退出且没有留下截图"
fi
[ "$LOCKED" = 1 ] && [ "$NSHOT" -eq 0 ] && fin 4 "进程存活，但屏幕锁定，窗口与画面未验证（请解锁后重跑）"
if [ -z "$EXITED" ] && [ -z "$WIN" ] && [ "$LOCKED" != 1 ]; then
  fin 1 "进程存活但 ${SECS}s 内没有出现可见窗口"
fi
[ -n "$WIN" ] && log "窗口：#${WIN%% *}  ${WIN#* }"
if [ "$CAP_TRIED" = 1 ] && [ "$CAP_OK" = 0 ]; then
  warn "screencapture 截不到窗口：终端没有「屏幕录制」权限（系统设置 → 隐私与安全性 → 屏幕录制）"
fi

# 3a. 窗口截图是权威判据
if [ ${#WINSHOTS[@]} -gt 0 ]; then
  BC=0; python3 "$RELEASE_DIR/lib/blank-check.py" "${WINSHOTS[@]}" > "$SW/blank-win.txt" || BC=$?
  if [ "$BC" -ne 0 ]; then
    sed 's/^/  /' "$SW/blank-win.txt" >&2
    fin 1 "窗口截图全部空白（${#WINSHOTS[@]} 张）——窗口没有呈现画面"
  fi
  ok=$(grep -c ' ok ' "$SW/blank-win.txt" || true)
  fin 0 "渲染已验证：窗口截图 ${ok}/${#WINSHOTS[@]} 张非空白（screencapture）"
fi
# 3b/3c. 游戏自己写的截图（ZAN_SMOKE_SHOT 的 ZPX1 或 --env 指定的开关）
if [ ${#GAMESHOTS[@]} -eq 0 ]; then
  fin 3 "窗口正常但没有截图，画面未验证（给终端开屏幕录制权限，或让游戏实现 ZAN_SMOKE_SHOT，或用 --env 传游戏自带的截图开关）"
fi
BC=0; python3 "$RELEASE_DIR/lib/blank-check.py" "${GAMESHOTS[@]}" > "$SW/blank.txt" || BC=$?
ok=$(grep -c ' ok ' "$SW/blank.txt" || true); total=${#GAMESHOTS[@]}
if [ "$BC" -ne 0 ]; then
  sed 's/^/  /' "$SW/blank.txt" | tail -5 >&2
  fin 1 "游戏截图全部空白（${total} 张）——画面没有渲染出来"
fi
fin 0 "渲染已验证：游戏截图 ${ok}/${total} 张非空白（离屏/游戏自截，证明绘制管线；窗口呈现未经外部截图确认）"
