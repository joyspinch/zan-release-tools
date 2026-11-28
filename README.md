# tools/release —— 所有 Zan 游戏共用的 Steam 发行打包工具

构建 → 打包 → 签名 → 公证 → depot。所有产物写到 `tools/release/out/`（已 gitignore），**不改游戏目录、不改 zan-lang、不上传任何东西**。

## 一页流程

```bash
cd tools/release

# 0. 第三方许可声明（每次升级 zan-lang 后重跑；--strict 有未确认项时退出码 2）
python3 third-party-licenses.py            # → out/THIRD_PARTY_NOTICES[-mac|-win|-linux].txt

# 1+2. macOS：构建 universal .app → ad-hoc 签名 → zip/dmg
./package-mac.sh ../../zhafantian --name 炸翻天 --name-en "Zha Fan Tian" \
    --bundle-id com.yourstudio.zhafantian --version 1.0.0 --icon icon-1024.png \
    --category public.app-category.card-games --dmg --smoke

# 3+4. 正式版：Developer ID 签名 + hardened runtime + 公证 + staple【未实测】
./package-mac.sh ../../zhafantian ...同上... \
    --sign "Developer ID Application: Your Name (TEAMID)" --notarize zan-notary \
    --steam-sdk ~/steamworks/sdk

# Windows（在 Windows 上，PowerShell 7 + Git Bash）
pwsh ./package-win.ps1 -Game ..\..\zhafantian -Version 1.0.0 -Name 炸翻天 -Icon icon.png `
     -Company "你的工作室" -SteamSdk D:\steamworks\sdk

# Linux / Steam Deck（在 Linux 上，建议 Steam Runtime sniper SDK 容器）
./package-linux.sh ../../zhafantian --version 1.0.0 --steam-sdk ~/steamworks/sdk

# 5. SteamPipe 构建脚本（只生成，不上传）
./steam-depot/make-vdf.sh --game zhafantian --appid <AppID> \
    --depot-win <id> --depot-mac <id> --depot-linux <id> --preview
steamcmd +login <构建账号> +run_app_build "$PWD/out/zhafantian/steam/app_build_<AppID>.vdf" +quit
```

每个脚本 `--help` 有完整参数。产物位置：

| 平台 | 产物 | depot 内容根 |
|---|---|---|
| macOS | `out/<游戏>/mac/<名>.app`、`<名>-<版本>-mac.zip`、`.dmg` | `out/<游戏>/mac/`（zip/dmg 被排除） |
| Windows | `out/<游戏>/depot-win64/<exe>.exe` | 同左 |
| Linux | `out/<游戏>/depot-linux/<exe>` | 同左 |
| 许可 | `out/THIRD_PARTY_NOTICES-*.txt`、`THIRD_PARTY_UNRESOLVED*.md` | 自动复制进各平台包 |
| 日志 | `out/logs/<游戏>-<参数>.log`（zanc 完整输出） | — |

## 各脚本做了什么

**package-mac.sh**
- 调游戏自己的 `build.sh`（`OUT=` 指向临时目录），加 `--publish --link-mode static --target macos-arm64/x64`，`lipo` 合成 universal。
- 用交叉目标而不是本机目标：本机链接会把 minos 写成宿主系统版本（实测 27.2），老系统打不开；交叉目标固定 `-platform_version macos 11.0`。脚本会检查包内每个 Mach-O 的 minos ≤ `LSMinimumSystemVersion`。
- 交叉构建经**影子 ZAN_HOME**（`out/.zan-shadow`，符号链接镜像 zan-lang，唯独去掉 `build/macos/<arch>/zanrt_gui.o`），否则会白屏，根因见「已知问题 1」。构建后检查 exe 没有定义垫片符号。
- zan 驱动 dylib（libzan_gui/image/audio）放 `Contents/MacOS/`，和 exe 同目录（zanc 只写了 `@loader_path` rpath，且没留 headerpad，没法改到 Frameworks/）。
- Info.plist：版本、构建号、最低系统、高 DPI、自动显卡切换、类别、版权；中文名放 `zh-Hans.lproj`/`zh_CN.lproj` 的 `InfoPlist.strings`，`--name-en` 作基础名。
- PNG → 补成方形 → 10 个尺寸 iconset → `AppIcon.icns`。
- 签名由内到外（先 dylib，再整个包），不用 `--deep`。默认 ad-hoc；`--sign` 时加 `--timestamp --options runtime` 和 entitlements。默认 entitlements 只开 Steam 覆盖层需要的 `allow-dyld-environment-variables` + `disable-library-validation`，可用 `--entitlements` 换掉。
- 公证：`notarytool submit --wait`（用 keychain profile，脚本不碰账号密码）→ `stapler staple` → `spctl` 评估；dmg 也签名、公证、staple。
- `--smoke [秒]` 调 `smoke-mac.sh`（也能单独跑：`./smoke-mac.sh X.app --seconds 8`），见下节。

### 冒烟判据（smoke-mac.sh）

| 级 | 判据 | 需要什么 |
|---|---|---|
| 0 | 驱动以 dylib 分发时，exe 不得定义 `zan_gui_present_full / event_seq / event_flag`（白屏根因） | 无，静态检查 |
| 1 | 进程 N 秒内不崩；提前退出时退出码必须为 0 且留下了截图 | 无 |
| 2 | 进程有在屏幕上、尺寸 > 1 的普通窗口 | 屏幕未锁定（不需要录屏权限） |
| 3 | 截图不是单色（`lib/blank-check.py`：主色占比 < 98.5% 且颜色数 > 3） | 下面三种截图来源之一 |

截图来源（有一种就行）：
1. **终端有「屏幕录制」权限**（系统设置 → 隐私与安全性 → 屏幕录制）：自动 `screencapture -l <窗口号>`。
2. **游戏侧约定 `ZAN_SMOKE_SHOT`（推荐各游戏都实现，约 5 行）**：冒烟时总会设置 `ZAN_SMOKE=1` 和 `ZAN_SMOKE_SHOT=<目录>/smoke.png`。游戏检测到 `ZAN_SMOKE_SHOT` 非空时，正常渲染约 2 秒（或 ≥60 帧）后执行 `Snap.Window(path)`，然后可以 `host.RequestStop()` 退出（退出码 0）。
3. **`--smoke-env K=V`** 传游戏已有的截图开关，`{SHOTDIR}` 会替换成截图目录，例如 zhafantian：`--smoke-env 'ZFT_MUTE=1' --smoke-env 'ZFT_TOUR={SHOTDIR}'`。

退出码：0 渲染已验证；1 失败（打包中止）；3 窗口正常但没截图（未验证）；4 屏幕锁定（未验证）。3/4 默认只警告，加 `--smoke-strict` 时当失败。**锁屏时 GuiHost 卡在 WaitEvent，窗口类验证全部无效，请先解锁。**

**package-win.ps1**：Windows 上用 Git Bash 跑 build.sh；`-Icon` 透传给 zanc `--icon`；整理 depot（exe、驱动 DLL、steam_api64.dll、声明）。PE 头会检查是不是 x64。**版本资源**：zanc 不支持 VERSIONINFO，PATH 里有 [rcedit](https://github.com/electron/rcedit) 时由它写入，没有就跳过并警告。Authenticode 签名留了注释位置，没有实现。

**package-linux.sh**：Linux 宿主上本机构建；`--prebuilt` 可以收拢别处构建好的产物；有 readelf/ldd 时检查依赖与 `$ORIGIN` rpath；`--tar` 另出 tar.gz。

**third-party-licenses.py**：扫 `src/third_party/`（看哪些驱动 `#include` 了它）、各驱动 `static/*.libs`（静态链接需要的库）、`toolchain/linux-musl` 与 `toolchain/win-x64/mingw` 里的归档，再从仓库里提取版本和许可全文。无法自动确认的项写进 `THIRD_PARTY_UNRESOLVED*.md`；补全办法是把全文放进 `licenses/<键>.txt`。

## 实测状态（2026-11-27，macOS 27.2 arm64）

| 路径 | 状态 |
|---|---|
| macOS 构建 + universal 合成 + icns + Info.plist + ad-hoc 签名 + zip + dmg | ✅ 实测（zhafantian：.app 17M、zip 6.6M、dmg 8.3M） |
| `codesign --verify --strict`、`hdiutil verify` | ✅ 通过 |
| **画面**：universal .app 的 arm64 原生 / x86_64 经 Rosetta | ✅ 修复后实测：`--smoke-strict` 截图 8/8 非空白；Rosetta 巡演 22/22 非空白，人工看过牌桌截图 |
| 冒烟能抓住白屏 | ✅ 旧（带垫片）产物：静态检查直接失败；巡演截图 22/22 判为空白 |
| `--native-link`（本机链接 + MACOSX_DEPLOYMENT_TARGET=11.0） | ✅ 能打包，冒烟通过（6.9M，仅 arm64）；现在只作对照/兜底 |
| Developer ID 签名 / hardened runtime / 公证 / staple | ⚠️ **未实测**，需要 Apple 开发者账号 |
| Windows 交叉编译（`--target win-x64`） | ❌ zan-lang 问题：`Zan.Gui` Win32 后端交叉编译失败（`AtomicInt` 没有 `NativeStore`） |
| Linux 交叉编译（`--target linux-x64`） | ❌ zan-lang 问题：全静态 musl 链接缺 -lm/-ldl/-lpthread、freetype/fontconfig 搜索路径，补上后仍缺 `zan_gui_composite_surface` 等符号；而且静态 musl 程序本来就加载不了 X11/GL |
| package-win.ps1 在 Windows 上运行 | ⚠️ **未实测**（本机没有 pwsh） |
| package-linux.sh 在 Linux 上运行 | ⚠️ **未实测**（只验证过非 Linux 宿主上的报错路径） |
| make-vdf.sh 生成 VDF | ✅ 实测（AppID 480 生成）；没有上传 |
| third-party-licenses.py | ✅ 实测；mac 0 项待补，win 9 项，linux 8 项 |

## 已知问题

1. **交叉目标白屏（已绕过，根因在 zan-lang）**：zanc 的 macOS 交叉链接（`src/compiler/driver/linker_cross_apple.c`）只要用到 zan_gui，就无条件链入 `build/macos/<arch>/zanrt_gui.o`（源码 `src/drivers/gui/gui_compat_mac.c`，给旧版驱动用的兼容垫片）。垫片里 `zan_gui_present_full` 是空函数，`zan_gui_event_seq` 是自增计数，`zan_gui_event_flag` 恒为 0。exe 内的定义优先于 `libzan_gui.dylib` 的真实实现，结果是从不 present、GuiHost 判窗口不可见、Render 不被调用 → 白屏。本机目标链接不带垫片，所以正常。**之前「SDK 版本 11.0 导致 AppKit 兼容模式」的猜测是错的**：用 `vtool` 把 SDK 改成 27.2 仍然白屏，去掉垫片后 SDK 仍是 11.0 但画面正常。
   本工具的绕法：影子 ZAN_HOME（见 `lib/common.sh` 的 `make_mac_shadow`）。zan-lang 的正式修复应是：删掉这个垫片，或只在驱动缺这些导出时才链。修好后影子树无害，可以去掉。
2. **驱动按裸文件名 dlopen**：静态链接的程序也会从**当前工作目录**加载同名 `libzan_gui.dylib`（实测 /tmp 里别人的 dylib 被加载，类名冲突）。这是 zan-lang 的 dylib 劫持隐患，已记录，没有修改。`--smoke` 在空目录里运行来规避。
3. Windows/Linux 交叉编译不可用（见上表）：这两个平台目前都要在本机构建。

## 各游戏怎么重打 mac 包

旧的 `.app` 若是 2026-11-27 这次修复之前用默认（交叉）路径打的，都会白屏，需要重打：

```bash
# 默认路径（universal，修复后）；--smoke-strict 要求截图验证通过
tools/release/package-mac.sh <游戏目录> --name … --bundle-id … --version … --icon … --dmg --smoke --smoke-strict
# 先确认旧包是否中招（静态检查，几秒钟）
tools/release/smoke-mac.sh <旧的 X.app> --seconds 6
```

- 游戏若实现了 `ZAN_SMOKE_SHOT` 约定，`--smoke-strict` 就能在任何机器上验证画面；否则要给终端开屏幕录制权限，或用 `--smoke-env` 传游戏自带的截图开关。
- 之前因白屏改用 `--native-link` 的游戏（如 survivors 的 `package.sh`）可以改回默认路径，换回 universal 和 minos 11.0。

## 需要你自己准备的

- **Apple**：Apple Developer Program 会员（每年 99 美元）→ 在钥匙串里装好「Developer ID Application」证书；用 `xcrun notarytool store-credentials zan-notary --apple-id … --team-id …` 建公证配置（App 专用密码由你自己输入，脚本只用配置名）。
- **Steam**：Steamworks 合作伙伴账号（每个应用 100 美元 Steam Direct 费）、AppID、在后台建好各平台 depot 并记下 DepotID、配置启动选项、一个 steamcmd 构建账号；从后台下载 Steamworks SDK（`--steam-sdk` 指向其中的 `sdk/`）。
- **Windows 机器**：zan-lang Windows SDK、PowerShell 7、Git for Windows；可选 rcedit（版本资源）、代码签名证书（降低 SmartScreen 拦截）。
- **Linux 机器 / 容器**：在 Linux 上构建 zan-lang 与游戏（建议 Steam Runtime sniper SDK）。
- **许可补全**：`out/THIRD_PARTY_UNRESOLVED.md` 里列出的 FreeType/fontconfig/expat/mingw-w64/winpthreads/WebView2 全文与版本。
- **图标**：每个游戏一张 1024×1024 PNG；bundle id 换成你自己的反向域名。
