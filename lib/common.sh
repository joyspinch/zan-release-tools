# tools/release 共用函数（被 package-*.sh source；不要直接执行）
# 约定：所有产物只写到 $OUT_ROOT（默认 tools/release/out/<游戏>/）或调用方给的目录，
#       绝不写回游戏目录；构建用游戏自己的 build.sh，靠 OUT= 把产物导到临时目录。

RELEASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZAN_HOME="${ZAN_HOME:-$(cd "$RELEASE_DIR/../.." && [ -d "$PWD/../zan-lang" ] && cd "$PWD/../zan-lang" && pwd || echo "$HOME/Desktop/zan-lang")}"
ZAN_PACKAGES_DIR="${ZAN_PACKAGES_DIR:-$(dirname "$ZAN_HOME")/zan-packages-split}"
export ZAN_HOME ZAN_PACKAGES_DIR

log()  { printf '\033[36m[release]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[33m[release] 警告：\033[0m%s\n' "$*" >&2; }
die()  { printf '\033[31m[release] 错误：\033[0m%s\n' "$*" >&2; exit 1; }

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "缺少命令 $1"; }

# 校验 x.y.z（允许 x.y.z.w，Windows 文件版本需要四段）
check_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "版本号必须是 x.y.z：$1"
}

# 解析游戏目录 → 绝对路径，确认有 build.sh
resolve_game() {
  local g="$1"
  [ -n "$g" ] || die "缺少 <游戏目录>"
  [ -d "$g" ] || die "游戏目录不存在：$g"
  g="$(cd "$g" && pwd)"
  [ -x "$g/build.sh" ] || [ -f "$g/build.sh" ] || die "$g 下没有 build.sh"
  printf '%s' "$g"
}

# build_game <游戏目录> <输出可执行文件路径> [额外 zanc 参数...]
# 调用游戏自己的 build.sh（它会把 "$@" 透传给 zanc）。发布档 + 驱动静态链接。
# build.sh 普遍用 grep 吞掉 zanc 输出并以 `test -x` 判成败，所以这里另存完整日志。
build_game() {
  local game="$1" out="$2"; shift 2
  local tag; tag="$(basename "$game")-$(printf '%s' "$*" | tr -c 'A-Za-z0-9-' '_' | cut -c1-60)"
  local logf="$RELEASE_DIR/out/logs/$tag.log"
  mkdir -p "$(dirname "$out")" "$RELEASE_DIR/out/logs"
  rm -f "$out"
  log "构建 $(basename "$game") → $out  (zanc 额外参数：--publish --no-strict-null --link-mode static $*)"
  if ! OUT="$out" bash "$game/build.sh" --publish --no-strict-null --link-mode static "$@" >"$logf" 2>&1; then
    grep -v "could not be resolved" "$logf" | tail -25 >&2
    die "构建失败，完整日志：$logf"
  fi
  [ -f "$out" ] || die "build.sh 返回成功但没有产出 $out（日志：$logf）"
}

# 在 Steamworks SDK 里找 redistributable（用户自己下载 SDK，路径传 --steam-sdk）
# steam_redist <sdk目录> <osx|win64|linux64>
steam_redist() {
  local sdk="$1" plat="$2" f
  case "$plat" in
    osx)     f="$sdk/redistributable_bin/osx/libsteam_api.dylib" ;;
    win64)   f="$sdk/redistributable_bin/win64/steam_api64.dll" ;;
    linux64) f="$sdk/redistributable_bin/linux64/libsteam_api.so" ;;
  esac
  [ -f "$f" ] || die "Steamworks SDK 中找不到 $f（--steam-sdk 应指向解压后的 sdk/ 目录）"
  printf '%s' "$f"
}

# 写 steam_appid.txt —— 仅开发/测试用：Valve 建议正式 depot 不要带它
# （从 Steam 客户端启动时由 Steam 提供 AppID；带了反而让非 Steam 启动也能跑）。
write_appid() {
  local dir="$1" appid="$2"
  [[ "$appid" =~ ^[0-9]+$ ]] || die "--steam-appid 必须是数字"
  printf '%s\n' "$appid" > "$dir/steam_appid.txt"
  warn "已写入 steam_appid.txt（仅供测试；上传正式 depot 前请去掉 --steam-appid）"
}

# 复制第三方声明。游戏自己的 LICENSE（仓库里多是 MIT 源码许可）故意不复制：
# 商业版的最终用户许可由发行方决定，需要时用 --extra 显式带上。
# copy_legal <目标目录> <mac|win|linux>：优先用该平台那份，没有就用合并版
copy_legal() {
  local dest="$1" plat="${2:-}" f
  mkdir -p "$dest"
  f="$RELEASE_DIR/out/THIRD_PARTY_NOTICES-$plat.txt"
  [ -n "$plat" ] && [ -f "$f" ] || f="$RELEASE_DIR/out/THIRD_PARTY_NOTICES.txt"
  if [ -f "$f" ]; then
    cp "$f" "$dest/THIRD_PARTY_NOTICES.txt"
  else
    warn "还没有生成 THIRD_PARTY_NOTICES.txt（先跑 python3 third-party-licenses.py）"
  fi
}

human_size() { du -sh "$1" 2>/dev/null | awk '{print $1}'; }

# ---------------------------------------------------------------------------
# macOS 交叉目标的影子 ZAN_HOME（绕开 zanrt_gui.o 兼容垫片）
#
# 根因（2026-11-27 定位）：zanc 的 macOS 交叉链接（src/compiler/driver/linker_cross_apple.c）
# 只要程序用到 zan_gui，就无条件把 build/macos/<arch>/zanrt_gui.o（源 src/drivers/gui/gui_compat_mac.c，
# 给旧版驱动用的兼容垫片）链进 exe。垫片自己定义了 zan_gui_present_full（空函数）、
# zan_gui_event_seq（自增计数）、zan_gui_event_flag（恒 0）、draw_polybatch 等；exe 内定义优先于
# libzan_gui.dylib 的真实实现 → 从不 present、GuiHost 判窗口不可见、Render 不被调用 → 白屏。
# 本机目标链接不带这个垫片，所以正常。
#
# 不改 zan-lang 的绕法：在 out/.zan-shadow 用符号链接镜像整个 zan-lang，唯独 build/macos/<arch>/
# 下不放 zanrt_gui.o。zanc 用 _NSGetExecutablePath 定位自身（不解析符号链接），于是在影子树里
# 找不到垫片就不链；toolchain/ 回退路径相对 build/（影子里不存在）和 cwd（游戏目录，也不存在）。
# 所有游戏的 build.sh 都认 ZAN_HOME 环境变量。
make_mac_shadow() {
  local Z="$ZAN_HOME" S="$RELEASE_DIR/out/.zan-shadow" e b f
  [ -x "$Z/build/zanc" ] || die "找不到 $Z/build/zanc"
  rm -rf "$S"; mkdir -p "$S/build/macos"
  for e in "$Z"/* "$Z"/.[!.]*; do
    [ -e "$e" ] || continue; b="$(basename "$e")"
    [ "$b" = build ] || ln -s "$e" "$S/$b"
  done
  for e in "$Z"/build/* "$Z"/build/.[!.]*; do
    [ -e "$e" ] || continue; b="$(basename "$e")"
    [ "$b" = macos ] || ln -s "$e" "$S/build/$b"
  done
  for e in "$Z"/build/macos/*; do
    b="$(basename "$e")"
    if [ -d "$e" ]; then
      mkdir -p "$S/build/macos/$b"
      for f in "$e"/*; do [ "$(basename "$f")" = zanrt_gui.o ] || ln -s "$f" "$S/build/macos/$b/"; done
    else
      ln -s "$e" "$S/build/macos/$b"
    fi
  done
  [ ! -e "$S/build/toolchain" ] || die "影子树意外含 build/toolchain，垫片回退路径未被屏蔽"
  printf '%s' "$S"
}

# 2026-12 起 zan-lang 把 GUI 换成纯 Zan 平台实现，物理删除了 libzan_gui 原生驱动；
# 交叉链接只在程序导入 zan_gui 驱动时才链 zanrt_gui.o，新引擎下不再导入，垫片问题自然消失
# （实测 zhafantian：链接命令里没有 zanrt_gui.o，exe 只依赖 libSystem/libobjc/libc++abi）。
# 影子树只在 zan-lang 仍随包带 libzan_gui 驱动（旧引擎）时才需要。
zan_has_native_gui_driver() {
  ls "$ZAN_HOME"/packages/Zan.Gui/src/Gui/drivers/macos-*/libzan_gui.dylib >/dev/null 2>&1
}

# 垫片符号守卫：exe 里若"定义"了这些本应来自 libzan_gui 的符号，说明垫片被链进来了。
# 适用于交叉产物（新旧引擎都不应定义）；旧引擎的本机静态链接会合法地把它们链进 exe，不要对其使用。
check_no_gui_shim() {
  local exe="$1" s bad="" syms
  # 先落到变量：管道里 grep -q 提前退出会让上游吃 SIGPIPE，pipefail 下整条判为失败
  syms="$(nm -U -arch all "$exe" 2>/dev/null | awk '$2 ~ /^[TtDdSs]$/ {print $NF}' || true)"
  for s in _zan_gui_present_full _zan_gui_event_seq _zan_gui_event_flag; do
    if grep -qx -- "$s" <<<"$syms"; then bad="$bad $s"; fi
  done
  [ -z "$bad" ] || die "$(basename "$exe") 定义了$bad —— zanrt_gui.o 兼容垫片被链入，产物会白屏"
}
