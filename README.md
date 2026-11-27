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
- zan 驱动 dylib（libzan_gui/image/audio）放 `Contents/MacOS/`，和 exe 同目录（zanc 只写了 `@loader_path` rpath，且没留 headerpad，没法改到 Frameworks/）。
- Info.plist：版本、构建号、最低系统、高 DPI、自动显卡切换、类别、版权；中文名放 `zh-Hans.lproj`/`zh_CN.lproj` 的 `InfoPlist.strings`，`--name-en` 作基础名。
- PNG → 补成方形 → 10 个尺寸 iconset → `AppIcon.icns`。
- 签名由内到外（先 dylib，再整个包），不用 `--deep`。默认 ad-hoc；`--sign` 时加 `--timestamp --options runtime` 和 entitlements。默认 entitlements 只开 Steam 覆盖层需要的 `allow-dyld-environment-variables` + `disable-library-validation`，可用 `--entitlements` 换掉。
- 公证：`notarytool submit --wait`（用 keychain profile，脚本不碰账号密码）→ `stapler staple` → `spctl` 评估；dmg 也签名、公证、staple。
- `--smoke` 在空目录里启动包内程序 N 秒，确认没有立刻崩。

**package-win.ps1**：Windows 上用 Git Bash 跑 build.sh；`-Icon` 透传给 zanc `--icon`；整理 depot（exe、驱动 DLL、steam_api64.dll、声明）。PE 头会检查是不是 x64。**版本资源**：zanc 不支持 VERSIONINFO，PATH 里有 [rcedit](https://github.com/electron/rcedit) 时由它写入，没有就跳过并警告。Authenticode 签名留了注释位置，没有实现。

**package-linux.sh**：Linux 宿主上本机构建；`--prebuilt` 可以收拢别处构建好的产物；有 readelf/ldd 时检查依赖与 `$ORIGIN` rpath；`--tar` 另出 tar.gz。

**third-party-licenses.py**：扫 `src/third_party/`（看哪些驱动 `#include` 了它）、各驱动 `static/*.libs`（静态链接需要的库）、`toolchain/linux-musl` 与 `toolchain/win-x64/mingw` 里的归档，再从仓库里提取版本和许可全文。无法自动确认的项写进 `THIRD_PARTY_UNRESOLVED*.md`；补全办法是把全文放进 `licenses/<键>.txt`。

## 实测状态（2026-11-27，macOS 27.2 arm64）

| 路径 | 状态 |
|---|---|
| macOS 构建 + universal 合成 + icns + Info.plist + ad-hoc 签名 + zip + dmg | ✅ 实测（zhafantian：.app 15M、zip 6.2M、dmg 6.7–7.2M） |
| `codesign --verify --strict`、`hdiutil verify` | ✅ 通过 |
| 启动：arm64 原生、x86_64 经 Rosetta、`open` 启动 | ✅ 进程存活、窗口出现；自动巡演 22 步跑完（退出码 0） |
| `--native-link`（本机链接 + MACOSX_DEPLOYMENT_TARGET=11.0） | ✅ 能打包，冒烟通过（6.9M，仅 arm64） |
| Developer ID 签名 / hardened runtime / 公证 / staple | ⚠️ **未实测**，需要 Apple 开发者账号 |
| Windows 交叉编译（`--target win-x64`） | ❌ zan-lang 问题：`Zan.Gui` Win32 后端交叉编译失败（`AtomicInt` 没有 `NativeStore`） |
| Linux 交叉编译（`--target linux-x64`） | ❌ zan-lang 问题：全静态 musl 链接缺 -lm/-ldl/-lpthread、freetype/fontconfig 搜索路径，补上后仍缺 `zan_gui_composite_surface` 等符号；而且静态 musl 程序本来就加载不了 X11/GL |
| package-win.ps1 在 Windows 上运行 | ⚠️ **未实测**（本机没有 pwsh） |
| package-linux.sh 在 Linux 上运行 | ⚠️ **未实测**（只验证过非 Linux 宿主上的报错路径） |
| make-vdf.sh 生成 VDF | ✅ 实测（AppID 480 生成）；没有上传 |
| third-party-licenses.py | ✅ 实测；mac 0 项待补，win 9 项，linux 8 项 |

## 已知问题

1. **交叉目标构建的截图是全白**：用 `--target macos-*` 构建的 zhafantian，`ZFT_TOUR` 巡演截出来的 PNG 全是白的；同一时间本机目标构建能截到画面。驱动 dylib 两边逐字节相同，差别在 exe：交叉链接把 SDK 版本记成 11.0，AppKit 可能因此进入旧版兼容行为。由于本机没有屏幕录制权限，**没能确认真实画面是否正常**，而且之后几轮巡演连本机构建也卡住了，所以结论不确定。**发行前请在显示器上打开 .app 亲眼看一下**；如果画面异常，用 `--native-link` 对照（代价：只有 arm64，zan 运行时 .o 按宿主系统编译，需要在最低支持系统上试跑）。根本解决要 zanc 在交叉链接时传真实 SDK 版本（`-platform_version macos 11.0 <SDK>`），或在本机链接时加 `-mmacosx-version-min`。
2. **驱动按裸文件名 dlopen**：静态链接的程序也会从**当前工作目录**加载同名 `libzan_gui.dylib`（实测 /tmp 里别人的 dylib 被加载，类名冲突）。这是 zan-lang 的 dylib 劫持隐患，已记录，没有修改。`--smoke` 在空目录里运行来规避。
3. Windows/Linux 交叉编译不可用（见上表）：这两个平台目前都要在本机构建。

## 需要你自己准备的

- **Apple**：Apple Developer Program 会员（每年 99 美元）→ 在钥匙串里装好「Developer ID Application」证书；用 `xcrun notarytool store-credentials zan-notary --apple-id … --team-id …` 建公证配置（App 专用密码由你自己输入，脚本只用配置名）。
- **Steam**：Steamworks 合作伙伴账号（每个应用 100 美元 Steam Direct 费）、AppID、在后台建好各平台 depot 并记下 DepotID、配置启动选项、一个 steamcmd 构建账号；从后台下载 Steamworks SDK（`--steam-sdk` 指向其中的 `sdk/`）。
- **Windows 机器**：zan-lang Windows SDK、PowerShell 7、Git for Windows；可选 rcedit（版本资源）、代码签名证书（降低 SmartScreen 拦截）。
- **Linux 机器 / 容器**：在 Linux 上构建 zan-lang 与游戏（建议 Steam Runtime sniper SDK）。
- **许可补全**：`out/THIRD_PARTY_UNRESOLVED.md` 里列出的 FreeType/fontconfig/expat/mingw-w64/winpthreads/WebView2 全文与版本。
- **图标**：每个游戏一张 1024×1024 PNG；bundle id 换成你自己的反向域名。
