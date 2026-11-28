#!/usr/bin/env bash
# macOS .app 渲染冒烟（package-mac.sh --smoke 调用它，也可单独跑）
#
# 用法：smoke-mac.sh <X.app> [--seconds N] [--env K=V]... [--strict]
#
# 判据（逐级）：
#   0. 静态：驱动以 dylib 分发时，exe 不得定义 zanrt_gui.o 垫片符号（白屏根因，见 lib/common.sh）
#   1. 进程 N 秒内不崩（提前退出且退出码非 0 = 失败；退出码 0 且留下了截图 = 巡演型程序，正常）
#   2. 有属于该进程、在屏幕上、尺寸 > 1 的普通窗口（CGWindowList，不需要屏幕录制权限）
#   3. 画面非空白：收集截图后用 lib/blank-check.py 判断，至少一张不是单色
#      截图来源（任一即可）：
#        a. screencapture -l <窗口号>：终端有「屏幕录制」权限时可用（系统设置 → 隐私与安全性）
#        b. 游戏侧约定 ZAN_SMOKE_SHOT：本脚本总会设置 ZAN_SMOKE_SHOT=<目录>/smoke.png 和 ZAN_SMOKE=1；
#           游戏检测到 ZAN_SMOKE_SHOT 时，在正常渲染约 2 秒（或 ≥60 帧）后把窗口截图写到该路径，
#           然后可自行退出（退出码 0）。Zan 里一行：Snap.Window(path)。
#        c. --env 传游戏已有的截图开关，值里的 {SHOTDIR} 会替换为截图目录，
#           例如 zhafantian：--env 'ZFT_TOUR={SHOTDIR}'
# 退出码：0 = 渲染已验证；1 = 失败（崩溃 / 无窗口 / 截图全空白）；
#         3 = 窗口正常但没拿到截图，画面未验证（--strict 时当失败，退出码 1）；
#         4 = 屏幕锁定，无法验证窗口与画面（--strict 时当失败）
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

APP=""; SECS=8; STRICT=0; ENVS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --seconds) SECS="$2"; shift 2 ;;
    --env) ENVS+=("$2"); shift 2 ;;
    --strict) STRICT=1; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    -*) die "未知参数 $1" ;;
    *) APP="$1"; shift ;;
  esac
done
[ -d "$APP/Contents/MacOS" ] || die "不是 .app：$APP"
APP="$(cd "$APP" && pwd)"
EXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
PROBE="$RELEASE_DIR/lib/winprobe.swift"
# 0. 静态判据：驱动以 dylib 分发时，exe 不得自带 zanrt_gui.o 垫片符号（白屏根因，无需截图即可判定）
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

ENV_ARGS=("ZAN_SMOKE=1" "ZAN_SMOKE_SHOT=$SHOTDIR/smoke.png")
for e in ${ENVS[@]+"${ENVS[@]}"}; do ENV_ARGS+=("${e//\{SHOTDIR\}/$SHOTDIR}"); done
log "冒烟运行 ${SECS}s：$EXE（空目录启动，避免 cwd 里的同名 dylib 被加载）"
( cd "$SW/cwd" && exec env "${ENV_ARGS[@]}" "$APP/Contents/MacOS/$EXE" >"$SW/log" 2>&1 ) &
PID=$!

WIN=""; EXITED=""; RC=0
for _ in $(seq 1 "$SECS"); do
  sleep 1
  if ! kill -0 "$PID" 2>/dev/null; then
    wait "$PID" && RC=0 || RC=$?
    EXITED=1; PID=""; break
  fi
  if [ -z "$WIN" ] && [ "$LOCKED" != 1 ]; then
    WIN="$(swift "$PROBE" "$PID" 2>/dev/null | head -1 || true)"
  fi
done

# 进程还活着：顺手试一次窗口截图（需屏幕录制权限，没有就静默失败）
if [ -z "$EXITED" ] && [ -n "$WIN" ]; then
  screencapture -x -o -l "${WIN%% *}" "$SHOTDIR/window.png" 2>/dev/null || true
fi
[ -n "$PID" ] && { kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""; }

SHOTS=()
while IFS= read -r f; do SHOTS+=("$f"); done < <(find "$SHOTDIR" -name '*.png' -size +0 | sort)

if [ -n "$EXITED" ] && [ "$RC" -ne 0 ]; then
  tail -20 "$SW/log" >&2
  fin 1 "程序在 ${SECS}s 内异常退出（退出码 $RC）"
fi
if [ -n "$EXITED" ] && [ ${#SHOTS[@]} -eq 0 ]; then
  tail -20 "$SW/log" >&2
  fin 1 "程序在 ${SECS}s 内退出且没有留下截图"
fi
[ "$LOCKED" = 1 ] && [ ${#SHOTS[@]} -eq 0 ] && fin 4 "进程存活，但屏幕锁定，窗口与画面未验证"
if [ -z "$EXITED" ] && [ -z "$WIN" ] && [ "$LOCKED" != 1 ]; then
  fin 1 "进程存活但 ${SECS}s 内没有出现可见窗口"
fi
[ -n "$WIN" ] && log "窗口：#${WIN%% *}  ${WIN#* }"

if [ ${#SHOTS[@]} -eq 0 ]; then
  fin 3 "窗口正常但没有截图，画面未验证（给终端开屏幕录制权限，或让游戏实现 ZAN_SMOKE_SHOT，或用 --env 传游戏自带的截图开关）"
fi
BC=0; python3 "$RELEASE_DIR/lib/blank-check.py" "${SHOTS[@]}" > "$SW/blank.txt" || BC=$?
ok=$(grep -c ' ok ' "$SW/blank.txt" || true); total=${#SHOTS[@]}
if [ "$BC" -ne 0 ]; then
  sed 's/^/  /' "$SW/blank.txt" | tail -5 >&2
  fin 1 "截图全部空白（${total} 张）——画面没有渲染出来"
fi
fin 0 "渲染已验证（${ok}/${total} 张截图非空白）"
