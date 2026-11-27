#!/usr/bin/env bash
# 由模板生成 SteamPipe 构建脚本（只生成文件，不上传、不登录、不调用 steamcmd）
#
# 用法：
#   steam-depot/make-vdf.sh --game <游戏目录名> --appid <AppID> [选项]
# 选项：
#   --depot-win <id>     Windows depot（默认 AppID+1）
#   --depot-mac <id>     macOS depot（默认 AppID+2）
#   --depot-linux <id>   Linux depot（默认 AppID+3）
#     ↑ 默认值只是常见约定，必须与 Steamworks 后台「SteamPipe → Depots」里实际建的一致
#   --desc <文本>        构建说明（默认 "<游戏> <日期>"）
#   --setlive <分支>     上传后设为该分支当前构建（不能是 default；正式发布在后台手动设）
#   --preview            Preview=1：只生成清单不上传，首次务必先这样试
#   --only <平台,...>    只包含 win,mac,linux 中的这些（默认：out/<游戏>/ 下存在的都包含）
#
# 内容根约定（package-*.sh 的默认输出）：
#   Windows  out/<游戏>/depot-win64/
#   macOS    out/<游戏>/mac/          （内含 <名>.app；zip/dmg 被 FileExclusion 排除）
#   Linux    out/<游戏>/depot-linux/
set -euo pipefail
source "$(dirname "$0")/../lib/common.sh"
HERE="$RELEASE_DIR/steam-depot"

GAME=""; APPID=""; DW=""; DM=""; DL=""; DESC=""; SETLIVE=""; PREVIEW=0; ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --game) GAME="$2"; shift 2 ;;
    --appid) APPID="$2"; shift 2 ;;
    --depot-win) DW="$2"; shift 2 ;;
    --depot-mac) DM="$2"; shift 2 ;;
    --depot-linux) DL="$2"; shift 2 ;;
    --desc) DESC="$2"; shift 2 ;;
    --setlive) SETLIVE="$2"; shift 2 ;;
    --preview) PREVIEW=1; shift ;;
    --only) ONLY="$2"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) die "未知参数 $1" ;;
  esac
done
[ -n "$GAME" ] || die "缺少 --game"
[[ "$APPID" =~ ^[0-9]+$ ]] || die "--appid 必须是数字（在 Steamworks 合作伙伴后台创建应用后获得）"
[ "$SETLIVE" != "default" ] || die "SteamPipe 不允许脚本直接设 default 分支，请在后台手动发布"
DW="${DW:-$((APPID+1))}"; DM="${DM:-$((APPID+2))}"; DL="${DL:-$((APPID+3))}"
DESC="${DESC:-$GAME $(date +%Y-%m-%d)}"
ROOT="$RELEASE_DIR/out/$GAME"
DEST="$ROOT/steam"; mkdir -p "$DEST/output"

esc() { local s="$1"; s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; printf '%s' "$s"; }
fill() {  # fill <模板> <输出> KEY=VAL...
  local tpl="$1" outf="$2"; shift 2
  python3 - "$tpl" "$outf" "$@" <<'PY'
import sys
tpl, out, *kv = sys.argv[1:]
s = open(tpl, encoding='utf-8').read()
for pair in kv:
    k, v = pair.split('=', 1)
    s = s.replace('{{' + k + '}}', v)
assert '{{' not in s, f"模板里还有未填的占位符：{out}"
open(out, 'w', encoding='utf-8').write(s)
PY
}

want() { [ -z "$ONLY" ] || [[ ",$ONLY," == *",$1,"* ]]; }
DEPOT_LINES=""
add_depot() {  # add_depot <平台> <depot id> <内容根>
  local plat="$1" id="$2" root="$3"
  [[ "$id" =~ ^[0-9]+$ ]] || die "$plat depot id 必须是数字"
  if [ ! -d "$root" ]; then
    if [ -n "$ONLY" ]; then die "$plat 内容根不存在：$root（先跑对应的 package-* 脚本）"; fi
    return 0
  fi
  if [ -f "$root/steam_appid.txt" ] || find "$root" -name steam_appid.txt | grep -q .; then
    warn "$plat 内容根里有 steam_appid.txt（测试用），FileExclusion 会排除根目录那份；建议正式包不要加 --steam-appid"
  fi
  fill "$HERE/depot_build.vdf.template" "$DEST/depot_build_$id.vdf" \
    "DEPOT_ID=$id" "CONTENT_ROOT=$(esc "$root")"
  DEPOT_LINES+=$'\t\t'"\"$id\" \"depot_build_$id.vdf\""$'\n'
  log "$plat → depot $id  内容根 $root ($(human_size "$root"))"
}
want win   && add_depot Windows "$DW" "$ROOT/depot-win64"
want mac   && add_depot macOS   "$DM" "$ROOT/mac"
want linux && add_depot Linux   "$DL" "$ROOT/depot-linux"
[ -n "$DEPOT_LINES" ] || die "out/$GAME/ 下没有任何平台的内容根，先跑 package-*.sh"

APP_VDF="$DEST/app_build_$APPID.vdf"
fill "$HERE/app_build.vdf.template" "$APP_VDF" \
  "APPID=$APPID" "DESC=$(esc "$DESC")" "PREVIEW=$PREVIEW" "SETLIVE=$(esc "$SETLIVE")" \
  "BUILD_OUTPUT=$(esc "$DEST/output")" "DEPOT_LINES=${DEPOT_LINES%$'\n'}"
log "已生成：$APP_VDF"
log "上传命令（请自行在装好 steamcmd 的机器上执行，需 Steam 构建账号 + Steam Guard）："
printf '  steamcmd +login <构建账号> +run_app_build "%s" +quit\n' "$APP_VDF"
