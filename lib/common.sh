# tools/release 共用函数（被 package-*.sh source；不要直接执行）
# 约定：所有产物只写到 $OUT_ROOT（默认 tools/release/out/<游戏>/）或调用方给的目录，
#       绝不写回游戏目录；构建用游戏自己的 build.sh，靠 OUT= 把产物导到临时目录。

RELEASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZAN_HOME="${ZAN_HOME:-$HOME/Desktop/zan-lang}"
export ZAN_HOME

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
  log "构建 $(basename "$game") → $out  (zanc 额外参数：--publish --link-mode static $*)"
  if ! OUT="$out" bash "$game/build.sh" --publish --link-mode static "$@" >"$logf" 2>&1; then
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
