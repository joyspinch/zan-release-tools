#!/usr/bin/env bash
# 打包 macOS .app（所有游戏共用）
#
# 用法：
#   package-mac.sh <游戏目录> --name <显示名> --bundle-id <id> --version <x.y.z> [选项]
#
# 必填：
#   --name <名>            显示名（可中文，如 炸翻天）；也是 .app 文件夹名
#   --bundle-id <id>       反向域名，如 com.yourstudio.zhafantian
#   --version <x.y.z>      CFBundleShortVersionString；CFBundleVersion 默认同值
# 常用：
#   --icon <png>           方形 PNG（建议 1024×1024）→ AppIcon.icns；不给则无图标
#   --name-en <名>         英文名：作 CFBundleName 基础值，--name 放 zh-Hans 本地化
#   --exe <名>             可执行文件名（默认 = 游戏目录名，ASCII）
#   --arch <a>             arm64（默认）| universal | x64
#                          2026-12 新引擎下 x86_64 切片在 Rosetta 上窗口不呈现（白屏，见 README 已知问题），
#                          所以默认只出 arm64；universal 要配 --smoke，冒烟会逐个切片验证
#   --category <uti>       默认 public.app-category.games（如 ...card-games / ...strategy-games）
#   --min-macos <v>        LSMinimumSystemVersion，默认 11.0（zanc 交叉目标固定按 11.0 链接）
#   --build-number <n>     CFBundleVersion（默认 = --version）
#   --copyright <文本>     NSHumanReadableCopyright
#   --resources <目录>     额外复制到 Contents/Resources/（可重复；zanc 已把游戏 assets/ 内嵌进可执行文件，一般不需要）
#   --extra <文件>         额外复制到 Contents/Resources/（如 EULA.txt，可重复）
#   --build-arg <参数>     透传给 build.sh → zanc（可重复）
#   --native-link          用本机目标链接（MACOSX_DEPLOYMENT_TARGET=--min-macos），只出本机架构。
#                          默认走 zanc 交叉目标（universal、minos 11.0）；旧引擎时自动用影子 ZAN_HOME 去垫片
#   --smoke [秒]           签名后跑 smoke-mac.sh：进程不崩 + 有可见窗口 + 截图非空白（默认 15 秒）；
#                          包里每个架构切片各跑一次（x86_64 在 Apple 芯片上经 Rosetta）
#   --smoke-env K=V        冒烟时额外传的环境变量（可重复；{SHOTDIR} 替换为截图目录），
#                          如 --smoke-env 'ZFT_TOUR={SHOTDIR}'；游戏通用约定见 README 的 ZAN_SMOKE_SHOT
#   --smoke-strict         画面未验证（没拿到截图 / 锁屏）也算失败
#   --out <目录>           产物目录（默认 tools/release/out/<游戏>/mac）
# Steam：
#   --steam-sdk <目录>     Steamworks SDK 的 sdk/ 目录；给了就把 libsteam_api.dylib 放进 Contents/MacOS
#   --steam-appid <id>     写 Contents/MacOS/steam_appid.txt（仅测试用，正式 depot 不要带）
# 签名 / 公证：
#   --sign "<身份>"        如 "Developer ID Application: Your Name (TEAMID)"；不给 = ad-hoc（-）
#   --entitlements <plist> 覆盖默认生成的最小 entitlements
#   --notarize <profile>   notarytool 钥匙串配置名（由用户事先 `xcrun notarytool store-credentials` 建好）
#   --dmg                  另打 .dmg（给了 --notarize 时 dmg 也会公证并 staple）
#   --no-zip               不打 zip
#
# 实测状态：ad-hoc 路径已在本机实测（zhafantian）；Developer ID 签名与公证路径【未实测】
# ——需要用户的 Apple 开发者账号。本脚本不读取、不导入、不修改任何钥匙串条目。
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

GAME=""; NAME=""; NAME_EN=""; BUNDLE_ID=""; VERSION=""; BUILD_NO=""; ICON=""; EXE=""
ARCH="arm64"; CATEGORY="public.app-category.games"; MIN_MACOS="11.0"; COPYRIGHT=""
SIGN="-"; ENTITLEMENTS=""; NOTARIZE=""; DMG=0; ZIP=1; OUT_DIR=""; NATIVE=0; SMOKE=0; SMOKE_STRICT=0; SMOKE_ENVS=()
STEAM_SDK=""; STEAM_APPID=""
RESOURCES=(); EXTRAS=(); BUILD_ARGS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="$2"; shift 2 ;;
    --name-en) NAME_EN="$2"; shift 2 ;;
    --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --build-number) BUILD_NO="$2"; shift 2 ;;
    --icon) ICON="$2"; shift 2 ;;
    --exe) EXE="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --category) CATEGORY="$2"; shift 2 ;;
    --min-macos) MIN_MACOS="$2"; shift 2 ;;
    --copyright) COPYRIGHT="$2"; shift 2 ;;
    --resources) RESOURCES+=("$2"); shift 2 ;;
    --extra) EXTRAS+=("$2"); shift 2 ;;
    --build-arg) BUILD_ARGS+=("$2"); shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --steam-sdk) STEAM_SDK="$2"; shift 2 ;;
    --steam-appid) STEAM_APPID="$2"; shift 2 ;;
    --sign) SIGN="$2"; shift 2 ;;
    --entitlements) ENTITLEMENTS="$2"; shift 2 ;;
    --notarize) NOTARIZE="$2"; shift 2 ;;
    --dmg) DMG=1; shift ;;
    --native-link) NATIVE=1; shift ;;
    --smoke) if [[ "${2:-}" =~ ^[0-9]+$ ]]; then SMOKE="$2"; shift 2; else SMOKE=15; shift; fi ;;
    --smoke-env) SMOKE_ENVS+=(--env "$2"); [ "$SMOKE" -gt 0 ] || SMOKE=15; shift 2 ;;
    --smoke-strict) SMOKE_STRICT=1; [ "$SMOKE" -gt 0 ] || SMOKE=15; shift ;;
    --no-zip) ZIP=0; shift ;;
    -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
    -*) die "未知参数 $1" ;;
    *) [ -z "$GAME" ] || die "多余的位置参数 $1"; GAME="$1"; shift ;;
  esac
done

GAME="$(resolve_game "$GAME")"
[ -n "$NAME" ] || die "缺少 --name"
[ -n "$BUNDLE_ID" ] || die "缺少 --bundle-id"
[[ "$BUNDLE_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "--bundle-id 只能含字母数字、连字符和点：$BUNDLE_ID"
[ -n "$VERSION" ] || die "缺少 --version"; check_version "$VERSION"
BUILD_NO="${BUILD_NO:-$VERSION}"
EXE="${EXE:-$(basename "$GAME")}"
[[ "$EXE" =~ ^[A-Za-z0-9_.-]+$ ]] || die "--exe 需为 ASCII 文件名：$EXE"
case "$ARCH" in universal) ARCHES=(arm64 x64) ;; arm64|x64) ARCHES=("$ARCH") ;; *) die "--arch 只能是 universal|arm64|x64" ;; esac
HOST_ARCH="$(uname -m)"; [ "$HOST_ARCH" = x86_64 ] && HOST_ARCH=x64
if [ "$NATIVE" = 1 ]; then
  [ "$ARCH" = universal ] && ARCHES=("$HOST_ARCH")
  [ "${ARCHES[0]}" = "$HOST_ARCH" ] || die "--native-link 只能出本机架构 $HOST_ARCH"
fi
[ -z "$ICON" ] || [ -f "$ICON" ] || die "图标不存在：$ICON"
[ -z "$NOTARIZE" ] || [ "$SIGN" != "-" ] || die "公证必须配合 --sign Developer ID（ad-hoc 签名无法公证）"
for c in lipo codesign plutil sips iconutil ditto install_name_tool otool; do need_cmd "$c"; done

GAME_ID="$(basename "$GAME")"
OUT_DIR="${OUT_DIR:-$RELEASE_DIR/out/$GAME_ID/mac}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zan-release-mac.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$OUT_DIR/$NAME.app"
log "游戏 $GAME_ID  版本 $VERSION  架构 ${ARCHES[*]}  签名 $([ "$SIGN" = - ] && echo ad-hoc || echo "$SIGN")"

# ---------------------------------------------------------------- 1. 构建
# 用 zanc 交叉目标 macos-arm64 / macos-x64 而不是本机目标：
# 本机链接会把 LC_BUILD_VERSION minos 打成宿主系统版本（实测 27.2），老系统无法启动；
# 交叉链接固定 -platform_version macos 11.0，且把 zan_gui 等驱动作为 dylib 放到 exe 旁。
SHADOW="$ZAN_HOME"
if [ "$NATIVE" != 1 ] && zan_has_native_gui_driver; then
  SHADOW="$(make_mac_shadow)"   # 旧引擎：绕开 zanrt_gui.o 垫片
  log "检测到旧版 libzan_gui 驱动，交叉构建走影子 ZAN_HOME（去掉 zanrt_gui.o 垫片）"
fi
for a in "${ARCHES[@]}"; do
  if [ "$NATIVE" = 1 ]; then
    # 本机链接：驱动静态链进 exe；zan 运行时 .o 按宿主系统编译，链接器会告警 "built for newer macOS"，
    # 意味着老系统上可能缺符号——发行前务必在最低支持版本的真机上试跑。
    MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS" build_game "$GAME" "$WORK/build-$a/$EXE" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
  else
    # 交叉目标（旧引擎时 SHADOW 是去掉 zanrt_gui.o 的影子树，见 lib/common.sh）
    ZAN_HOME="$SHADOW" build_game "$GAME" "$WORK/build-$a/$EXE" --target "macos-$a" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
    check_no_gui_shim "$WORK/build-$a/$EXE"
  fi
done

# ---------------------------------------------------------------- 2. 组装 .app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
FIRST="$WORK/build-${ARCHES[0]}"
merge() {  # merge <相对文件名> <目标路径>
  local rel="$1" dst="$2" srcs=() a
  for a in "${ARCHES[@]}"; do
    [ -f "$WORK/build-$a/$rel" ] || die "$a 构建缺少 $rel，无法合成 universal"
    srcs+=("$WORK/build-$a/$rel")
  done
  if [ ${#srcs[@]} -eq 1 ]; then cp "${srcs[0]}" "$dst"; else lipo -create "${srcs[@]}" -output "$dst"; fi
}
merge "$EXE" "$APP/Contents/MacOS/$EXE"
chmod +x "$APP/Contents/MacOS/$EXE"

# 驱动 dylib（@rpath/libzan_*.dylib）→ Contents/MacOS/，与 exe 同目录。
# zanc 产物只有 LC_RPATH=@loader_path，且链接时没留 headerpad，install_name_tool 无法再加
# @executable_path/../Frameworks（实测报 "larger updated load commands do not fit"），
# 所以不放 Frameworks/。dylib 在 MacOS/ 里逐个签名后，codesign/公证都接受。
DYLIBS=()
while IFS= read -r f; do DYLIBS+=("$(basename "$f")"); done < <(find "$FIRST" -maxdepth 1 -name '*.dylib' | sort)
for d in ${DYLIBS[@]+"${DYLIBS[@]}"}; do
  merge "$d" "$APP/Contents/MacOS/$d"
done
# 交叉构建的 exe 旁可能还有其它运行时文件（非 dylib），一并放进 MacOS/
while IFS= read -r f; do
  b="$(basename "$f")"
  case "$b" in "$EXE"|*.dylib|*.build.log|.zanc-*) continue ;; esac
  cp -R "$f" "$APP/Contents/MacOS/"
done < <(find "$FIRST" -mindepth 1 -maxdepth 1)
# 校验：主程序引用的每个 @rpath 库都在包内
for lib in $(otool -L "$APP/Contents/MacOS/$EXE" | awk '/@rpath\//{print $1}' | sed 's#@rpath/##'); do
  [ -f "$APP/Contents/MacOS/$lib" ] || die "主程序依赖 @rpath/$lib，但包内没有"
done

# Steam
if [ -n "$STEAM_SDK" ]; then
  # Valve 的 libsteam_api.dylib install_name 是 @loader_path/libsteam_api.dylib，所以放 MacOS/ 与 exe 同目录
  cp "$(steam_redist "$STEAM_SDK" osx)" "$APP/Contents/MacOS/libsteam_api.dylib"
fi
[ -z "$STEAM_APPID" ] || write_appid "$APP/Contents/MacOS" "$STEAM_APPID"

# 资源与附带文件
for r in ${RESOURCES[@]+"${RESOURCES[@]}"}; do [ -d "$r" ] || die "资源目录不存在：$r"; ditto "$r" "$APP/Contents/Resources/$(basename "$r")"; done
for e in ${EXTRAS[@]+"${EXTRAS[@]}"}; do [ -f "$e" ] || die "文件不存在：$e"; cp "$e" "$APP/Contents/Resources/"; done
copy_legal "$APP/Contents/Resources" mac

# 图标：PNG → 方形 1024 → iconset → icns
ICON_KEY=""
if [ -n "$ICON" ]; then
  IS="$WORK/AppIcon.iconset"; mkdir -p "$IS"
  w=$(sips -g pixelWidth "$ICON" | awk '/pixelWidth/{print $2}')
  h=$(sips -g pixelHeight "$ICON" | awk '/pixelHeight/{print $2}')
  s=$(( w > h ? w : h ))
  sips -s format png --padToHeightWidth "$s" "$s" "$ICON" --out "$WORK/sq.png" >/dev/null
  [ "$s" -ge 512 ] || warn "图标只有 ${s}px，建议至少 1024×1024"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz "$WORK/sq.png" --out "$IS/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz*2)) $((sz*2)) "$WORK/sq.png" --out "$IS/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$IS" -o "$APP/Contents/Resources/AppIcon.icns"
  ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
fi

# Info.plist —— 用 plutil 写值，避免中文/特殊字符的转义问题
xml_esc() { local s="$1"; s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; printf '%s' "$s"; }
BASE_NAME="${NAME_EN:-$NAME}"
COPYRIGHT_KEY=""
[ -z "$COPYRIGHT" ] || COPYRIGHT_KEY="<key>NSHumanReadableCopyright</key><string>$(xml_esc "$COPYRIGHT")</string>"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleName</key><string>$(xml_esc "$BASE_NAME")</string>
  <key>CFBundleDisplayName</key><string>$(xml_esc "$BASE_NAME")</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>$(xml_esc "$BUILD_NO")</string>
  <key>CFBundleExecutable</key><string>${EXE}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>CFBundleLocalizations</key><array><string>zh_CN</string><string>zh-Hans</string><string>en</string></array>
  ${ICON_KEY}
  <key>LSApplicationCategoryType</key><string>${CATEGORY}</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  ${COPYRIGHT_KEY}
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null || die "Info.plist 不合法"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# 中文显示名：zh-Hans / zh_CN 本地化（Finder、程序坞、启动台按系统语言显示）
for loc in zh-Hans zh_CN; do
  mkdir -p "$APP/Contents/Resources/$loc.lproj"
  printf '"CFBundleName" = "%s";\n"CFBundleDisplayName" = "%s";\n' "$NAME" "$NAME" \
    | iconv -f UTF-8 -t UTF-16 > "$APP/Contents/Resources/$loc.lproj/InfoPlist.strings"
done
if [ -n "$NAME_EN" ]; then
  mkdir -p "$APP/Contents/Resources/en.lproj"
  printf '"CFBundleName" = "%s";\n"CFBundleDisplayName" = "%s";\n' "$NAME_EN" "$NAME_EN" \
    | iconv -f UTF-8 -t UTF-16 > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
fi

# 最低系统版本自检：包内每个 Mach-O 的 minos 不得高于 LSMinimumSystemVersion
ver_gt() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ] && [ "$1" != "$2" ]; }
while IFS= read -r f; do
  file -b "$f" | grep -q Mach-O || continue
  for m in $(vtool -show-build "$f" 2>/dev/null | awk '/minos/{print $2}' | sort -u); do
    ver_gt "$m" "$MIN_MACOS" && die "$(basename "$f") 的 minos=$m 高于 LSMinimumSystemVersion=$MIN_MACOS"
  done
done < <(find "$APP/Contents" -type f \( -perm -u+x -o -name '*.dylib' \))

# ---------------------------------------------------------------- 3. 签名
# 由内向外逐个签，不用 --deep（Apple 已不推荐用它签名）。
xattr -cr "$APP"
CS_OPTS=(--force --sign "$SIGN")
if [ "$SIGN" != "-" ]; then
  # 【未实测】Developer ID：hardened runtime + 安全时间戳 + entitlements
  if [ -z "$ENTITLEMENTS" ]; then
    ENTITLEMENTS="$OUT_DIR/$EXE.entitlements"
    mkdir -p "$OUT_DIR"
    cat > "$ENTITLEMENTS" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <!-- Steam 覆盖层（Shift+Tab）靠 DYLD_INSERT_LIBRARIES 注入 Valve 签名的 dylib：
       hardened runtime 下需要这两项，否则覆盖层不出现。不接 Steam 的版本可删掉两项留空 dict。 -->
  <key>com.apple.security.cs.allow-dyld-environment-variables</key><true/>
  <key>com.apple.security.cs.disable-library-validation</key><true/>
</dict></plist>
ENT
  fi
  plutil -lint "$ENTITLEMENTS" >/dev/null || die "entitlements 不合法：$ENTITLEMENTS"
  CS_OPTS+=(--timestamp --options runtime)
fi
while IFS= read -r f; do
  codesign "${CS_OPTS[@]}" "$f"
done < <(find "$APP/Contents/MacOS" -type f -name '*.dylib')
if [ "$SIGN" = "-" ]; then
  codesign "${CS_OPTS[@]}" "$APP"
else
  codesign "${CS_OPTS[@]}" --entitlements "$ENTITLEMENTS" "$APP"
fi
codesign --verify --strict --verbose=2 "$APP" 2>&1 | sed 's/^/  /' >&2

# 冒烟：进程 + 窗口 + 画面（详见 smoke-mac.sh）
if [ "$SMOKE" -gt 0 ]; then
  SMOKE_ARGS=(--seconds "$SMOKE" ${SMOKE_ENVS[@]+"${SMOKE_ENVS[@]}"})
  [ "$SMOKE_STRICT" = 1 ] && SMOKE_ARGS+=(--strict)
  HOST_SLICE="$(uname -m)"
  for sl in $(lipo -archs "$APP/Contents/MacOS/$EXE"); do
    ARCH_ARGS=()
    if [ "$sl" != "$HOST_SLICE" ]; then
      if [ "$sl" = x86_64 ] && [ "$HOST_SLICE" = arm64 ]; then
        arch -x86_64 /usr/bin/true 2>/dev/null || { warn "未装 Rosetta，跳过 x86_64 切片冒烟"; continue; }
        ARCH_ARGS=(--arch x86_64)
      else
        warn "本机无法运行 $sl 切片，跳过其冒烟"; continue
      fi
    fi
    log "冒烟切片：$sl"
    SRC=0; "$RELEASE_DIR/smoke-mac.sh" "$APP" "${SMOKE_ARGS[@]}" ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} || SRC=$?
    case "$SRC" in
      0) ;;
      3|4) warn "$sl 切片画面未验证（见上），产物照常输出；正式发行前请人工确认或加 --smoke-strict" ;;
      *) die "$sl 切片冒烟失败（退出码 $SRC），停止打包（.app 留在 $APP 便于排查）$( [ "$sl" = x86_64 ] && echo '；新引擎 x86_64 呈现问题见 README，可改用 --arch arm64')" ;;
    esac
  done
fi

# ---------------------------------------------------------------- 4. 公证【未实测】
ZIP_PATH="$OUT_DIR/$NAME-$VERSION-mac.zip"
DMG_PATH="$OUT_DIR/$NAME-$VERSION-mac.dmg"
if [ -n "$NOTARIZE" ]; then
  need_cmd xcrun
  log "提交公证（notarytool，keychain profile：$NOTARIZE）……"
  ditto -c -k --keepParent "$APP" "$WORK/notarize.zip"
  xcrun notarytool submit "$WORK/notarize.zip" --keychain-profile "$NOTARIZE" --wait --output-format json \
    | tee "$OUT_DIR/notarize-app.json"
  grep -q '"status" *: *"Accepted"' "$OUT_DIR/notarize-app.json" \
    || die "公证未通过；用 xcrun notarytool log <id> --keychain-profile $NOTARIZE 查看原因"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose=2 "$APP" 2>&1 | sed 's/^/  /' >&2 || warn "spctl 评估未通过"
fi

# ---------------------------------------------------------------- 5. zip / dmg
if [ "$ZIP" = 1 ]; then
  rm -f "$ZIP_PATH"
  (cd "$OUT_DIR" && ditto -c -k --sequesterRsrc --keepParent "$NAME.app" "$ZIP_PATH")
fi
if [ "$DMG" = 1 ]; then
  rm -f "$DMG_PATH"
  STAGE="$WORK/dmg"; mkdir -p "$STAGE"
  ditto "$APP" "$STAGE/$NAME.app"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG_PATH"
  if [ "$SIGN" != "-" ]; then
    codesign --force --sign "$SIGN" --timestamp "$DMG_PATH"
    if [ -n "$NOTARIZE" ]; then
      xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARIZE" --wait --output-format json \
        | tee "$OUT_DIR/notarize-dmg.json"
      grep -q '"status" *: *"Accepted"' "$OUT_DIR/notarize-dmg.json" || die "dmg 公证未通过"
      xcrun stapler staple "$DMG_PATH"
    fi
  fi
fi

log "完成：$APP  ($(human_size "$APP"))"
[ "$ZIP" = 1 ] && log "      $ZIP_PATH  ($(human_size "$ZIP_PATH"))"
[ "$DMG" = 1 ] && log "      $DMG_PATH  ($(human_size "$DMG_PATH"))"
lipo -info "$APP/Contents/MacOS/$EXE" >&2
exit 0
