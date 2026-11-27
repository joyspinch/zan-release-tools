#!/usr/bin/env bash
# 打包 Linux / Steam Deck 版，整理成 Steam depot 目录
#
# 用法：
#   package-linux.sh <游戏目录> --version <x.y.z> [选项]
#   package-linux.sh <游戏目录> --version <x.y.z> --prebuilt <已构建产物目录>
#
# 选项：
#   --exe <名>            可执行文件名（默认 = 游戏目录名）
#   --prebuilt <目录>     不构建，直接收拢该目录里的 <exe> 与同目录 .so（在 Linux 机/CI 上构建好再拷回来）
#   --steam-sdk <目录>    Steamworks SDK 的 sdk/ 目录 → 带上 libsteam_api.so
#   --steam-appid <id>    写 steam_appid.txt（仅测试用）
#   --extra <文件>        额外附带文件（可重复）
#   --build-arg <参数>    透传给 build.sh → zanc（可重复）
#   --out <目录>          默认 tools/release/out/<游戏>/depot-linux
#   --tar                 另打 <游戏>-<版本>-linux-x64.tar.gz（非 Steam 渠道/测试用）
#
# 构建方式：
#   * Linux x86-64 宿主：本机构建（建议在 Steam Runtime "sniper" SDK 容器里跑，保证 glibc 兼容 Steam Deck）。
#   * 其它宿主：尝试 zanc --target linux-x64 交叉编译。【当前不可用】2026-11-27 在 macOS 上实测：
#       - linux-x64 交叉链接走 toolchain/linux-musl 全静态链接，GUI 驱动要的 -lm/-ldl/-lpthread、
#         -lfreetype/-lfontconfig 不在搜索路径；补上后仍缺 zan_gui_composite_surface 等符号
#         （随包 Linux zan_gui 静态库比 Mac 版旧）；
#       - 且全静态 musl 程序无法加载系统的 X11/Wayland/GL，本就不适合做桌面游戏。
#     结论：Linux 版需要在 Linux 上本机构建 zan-lang 与游戏，再用本脚本（或 --prebuilt）收拢。
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

GAME=""; VERSION=""; EXE=""; PREBUILT=""; STEAM_SDK=""; STEAM_APPID=""; OUT_DIR=""; TAR=0
EXTRAS=(); BUILD_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --exe) EXE="$2"; shift 2 ;;
    --prebuilt) PREBUILT="$2"; shift 2 ;;
    --steam-sdk) STEAM_SDK="$2"; shift 2 ;;
    --steam-appid) STEAM_APPID="$2"; shift 2 ;;
    --extra) EXTRAS+=("$2"); shift 2 ;;
    --build-arg) BUILD_ARGS+=("$2"); shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --tar) TAR=1; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    -*) die "未知参数 $1" ;;
    *) [ -z "$GAME" ] || die "多余的位置参数 $1"; GAME="$1"; shift ;;
  esac
done
GAME="$(resolve_game "$GAME")"
[ -n "$VERSION" ] || die "缺少 --version"; check_version "$VERSION"
GAME_ID="$(basename "$GAME")"
EXE="${EXE:-$GAME_ID}"
OUT_DIR="${OUT_DIR:-$RELEASE_DIR/out/$GAME_ID/depot-linux}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zan-release-linux.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

if [ -n "$PREBUILT" ]; then
  [ -f "$PREBUILT/$EXE" ] || die "$PREBUILT 下没有 $EXE"
  SRC="$PREBUILT"
else
  SRC="$WORK/build"
  if [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ]; then
    build_game "$GAME" "$SRC/$EXE" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
  else
    warn "非 Linux 宿主：尝试 zanc --target linux-x64 交叉编译（已知当前会失败，见脚本头注释）"
    build_game "$GAME" "$SRC/$EXE" --target linux-x64 ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
  fi
fi

# ---- 校验是 x86-64 ELF
if command -v file >/dev/null; then
  file -b "$SRC/$EXE" | grep -q 'ELF 64-bit.*x86-64' || die "$EXE 不是 Linux x86-64 ELF：$(file -b "$SRC/$EXE")"
fi

# ---- 组装 depot 目录：游戏根目录 = depot 根，Steam 安装后原样落地
rm -rf "$OUT_DIR"; mkdir -p "$OUT_DIR"
cp "$SRC/$EXE" "$OUT_DIR/$EXE"; chmod +x "$OUT_DIR/$EXE"
find "$SRC" -maxdepth 1 -name '*.so*' -exec cp {} "$OUT_DIR/" \;
[ -z "$STEAM_SDK" ] || cp "$(steam_redist "$STEAM_SDK" linux64)" "$OUT_DIR/libsteam_api.so"
[ -z "$STEAM_APPID" ] || write_appid "$OUT_DIR" "$STEAM_APPID"
for e in ${EXTRAS[@]+"${EXTRAS[@]}"}; do cp "$e" "$OUT_DIR/"; done
copy_legal "$OUT_DIR" linux

# ---- 依赖自检（只在 Linux 上有 ldd / readelf）
if command -v readelf >/dev/null; then
  readelf -d "$OUT_DIR/$EXE" | grep -E 'NEEDED|RUNPATH|RPATH' | sed 's/^/  /' >&2 || true
  if ! readelf -d "$OUT_DIR/$EXE" | grep -q 'ORIGIN' && ls "$OUT_DIR"/*.so >/dev/null 2>&1; then
    warn "可执行文件没有 \$ORIGIN rpath，旁边的 .so 可能加载不到"
  fi
fi
if [ "$(uname -s)" = Linux ] && command -v ldd >/dev/null; then
  (cd "$OUT_DIR" && LD_LIBRARY_PATH= ldd "./$EXE" | grep 'not found' && die "有未解析的动态库") || true
fi

if [ "$TAR" = 1 ]; then
  T="$(dirname "$OUT_DIR")/$GAME_ID-$VERSION-linux-x64.tar.gz"
  tar -C "$(dirname "$OUT_DIR")" -czf "$T" "$(basename "$OUT_DIR")"
  log "tar：$T ($(human_size "$T"))"
fi
log "depot 目录：$OUT_DIR ($(human_size "$OUT_DIR"))"
log "Steamworks 后台：启动选项 = $EXE，操作系统 = Linux + SteamOS；Steam Deck 建议选用 Steam Linux Runtime 3.0 (sniper)"
