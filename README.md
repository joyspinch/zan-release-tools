# tools/release —— 所有 Zan 游戏共用的 Steam 发行打包工具

构建 → 打包 → 签名 → 公证 → depot。所有产物写到 `tools/release/out/`（已 gitignore），**不改游戏目录、不改 zan-lang、不上传任何东西**。

## 一页流程

```bash
cd tools/release

# 0. 第三方许可声明（每次升级 zan-lang 后重跑；--strict 有未确认项时退出码 2）
python3 third-party-licenses.py            # → out/THIRD_PARTY_NOTICES[-mac|-win|-linux].txt

# 1+2. macOS：构建 arm64 .app（2026-12 起默认，见已知问题 4）→ ad-hoc 签名 → zip/dmg → 冒烟
./package-mac.sh ../../zhafantian --name 炸翻天 --name-en "Zha Fan Tian" \
    --bundle-id com.yourstudio.zhafantian --version 1.0.0 --icon icon-1024.png \
    --category public.app-category.card-games --dmg --smoke --smoke-strict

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
- 调游戏自己的 `build.sh`（`OUT=` 指向临时目录），加 `--publish --link-mode static --target macos-arm64`；`--arch universal` 时再编 `macos-x64` 并用 `lipo` 合成。**默认 arm64**（x86_64 切片在新引擎下白屏，见已知问题 4）。
- 用交叉目标而不是本机目标：本机链接会把 minos 写成宿主系统版本（实测 27.2），老系统打不开；交叉目标固定 `-platform_version macos 11.0`。脚本会检查包内每个 Mach-O 的 minos ≤ `LSMinimumSystemVersion`。
- **2026-12 新引擎**（zan-lang 删除了 libzan_gui 原生驱动，GUI 改为纯 Zan 平台实现）：exe 是单个自包含文件，`otool -L` 只依赖 `/usr/lib/libSystem`、`libobjc`、`libc++abi`；AppKit/Metal/OpenGL/GameController 等框架在运行时按**绝对路径** `dlopen`。不再有驱动 dylib 要复制（脚本仍会把 exe 旁出现的 `*.dylib` 原样收进 `Contents/MacOS/`，新引擎下为空）。zhafantian 的 arm64 .app 从 15M 降到 5.1M。
- 旧引擎（zan-lang 仍带 `libzan_gui.dylib` 时）自动走**影子 ZAN_HOME** 去掉 `zanrt_gui.o` 垫片（已知问题 1）；新引擎下交叉链接已不链垫片，影子树不再生成。所有交叉产物构建后都检查 exe 没有定义垫片符号。
- Info.plist：版本、构建号、最低系统、高 DPI、自动显卡切换、类别、版权；中文名放 `zh-Hans.lproj`/`zh_CN.lproj` 的 `InfoPlist.strings`，`--name-en` 作基础名。
- PNG → 补成方形 → 10 个尺寸 iconset → `AppIcon.icns`。
- 签名由内到外（先 dylib，再整个包），不用 `--deep`。默认 ad-hoc；`--sign` 时加 `--timestamp --options runtime` 和 entitlements。默认 entitlements 只开 Steam 覆盖层需要的 `allow-dyld-environment-variables` + `disable-library-validation`，可用 `--entitlements` 换掉。
- 公证：`notarytool submit --wait`（用 keychain profile，脚本不碰账号密码）→ `stapler staple` → `spctl` 评估；dmg 也签名、公证、staple。
- `--smoke [秒]` 对包里**每个架构切片**各调一次 `smoke-mac.sh`（x86_64 在 Apple 芯片上经 Rosetta；也能单独跑：`./smoke-mac.sh X.app [--arch x86_64]`），见下节。

### 冒烟判据（smoke-mac.sh）

| 级 | 判据 | 需要什么 |
|---|---|---|
| 0 | （仅旧引擎，.app 里有 `libzan_gui.dylib` 时）exe 不得定义 `zan_gui_present_full / event_seq / event_flag` | 无，静态检查；新引擎自动跳过 |
| 1 | 进程 N 秒内不崩；提前退出时退出码必须为 0 且留下了截图 | 无 |
| 2 | 进程有在屏幕上、尺寸 > 1 的普通窗口 | 屏幕未锁定（不需要录屏权限） |
| 3 | 截图不是单色（`lib/blank-check.py`：主色占比 < 98.5% 且颜色数 > 3；读 PNG/BMP/ZPX1） | 下面的截图来源之一 |

截图来源（按优先级）：
1. **【首选】外部窗口截图**：`screencapture -l <窗口号>`，窗口出现后一秒、中途、结束前各截一次。这是唯一能证明**窗口真的呈现了画面**的判据。需要运行脚本的终端（Claude 桌面应用 / Terminal / iTerm）有「屏幕录制」权限：系统设置 → 隐私与安全性 → 屏幕录制。窗口截图为空白就直接判失败。（2026-12-07 本机已有权限，实测可用。）
2. **【无权限时的兜底】游戏侧约定 `ZAN_SMOKE_SHOT`**：冒烟总会设置 `ZAN_SMOKE=1` 和 `ZAN_SMOKE_SHOT=<目录>/smoke.zpx`。游戏读到它时，正常渲染约 60 帧后，把**当前帧画布**用 `Canvas.WritePixels` 写成 ZPX1，然后 `host.RequestStop()` 退出（退出码 0）。旧约定里的 `Snap.Window`（窗口截图）随 `zan_gui` 驱动删除已失效，不要再用。实现（放在 `IGuiHostLoop.Render` 末尾，约 10 行，zhafantian 副本实测可用）：

   ```zan
   int smokeFrames;   // Loop 的字段
   public void Render(GuiHost host, Canvas c, double alpha) {
       // ……正常绘制……
       this.smokeFrames = this.smokeFrames + 1;
       if (this.smokeFrames == 60) {
           string shot = Environment.GetEnvironmentVariable("ZAN_SMOKE_SHOT");
           if (shot != null && shot != "") {      // 注意：未设置时可能返回空串而不是 null
               c.WritePixels(shot, 0, 0, c.Width(), c.Height());
               host.RequestStop();
           }
       }
   }
   ```
   `WritePixels` 会把 GPU 画布同步回 CPU 再写，拿到的就是这一帧的完整画面。用 `common/kit` 的游戏也可以用 `Kit.Snap.BeginOff(w, h)` → 正常绘制 → `Kit.Snap.EndOff(path, w, h)` 离屏渲染一帧。**局限**：它只能证明绘制管线正常，不能证明窗口呈现。实测 x86_64 切片的 ZPX1 正常，窗口却是白的（已知问题 4），所以发行前仍要至少在一台有录屏权限的机器上跑一次 1。
3. **`--smoke-env K=V`** 传游戏已有的截图开关，`{SHOTDIR}` 会替换成截图目录（PNG/BMP/ZPX1 都认）。
4. 调试用：`--no-screencapture` 跳过 1（模拟没权限的机器），`--arch x86_64` 测 Rosetta 切片。

退出码：0 渲染已验证（输出会注明是「窗口截图」还是「游戏截图」）；1 失败（打包中止）；3 窗口正常但没截图（未验证）；4 屏幕锁定（未验证）。3/4 默认只警告，加 `--smoke-strict` 时当失败。默认时长 15 秒；靠 ZAN_SMOKE_SHOT 兜底时，游戏启动较慢（zhafantian 约 13 秒才到第 120 帧），建议 `--smoke 25`。**锁屏时 GuiHost 卡在 WaitEvent，窗口类验证全部无效，请先解锁。**

**package-win.ps1**：Windows 上用 Git Bash 跑 build.sh；`-Icon` 透传给 zanc `--icon`；整理 depot（exe、驱动 DLL、steam_api64.dll、声明）。PE 头会检查是不是 x64。**版本资源**：zanc 不支持 VERSIONINFO，PATH 里有 [rcedit](https://github.com/electron/rcedit) 时由它写入，没有就跳过并警告。Authenticode 签名留了注释位置，没有实现。

**package-linux.sh**：Linux 宿主上本机构建；`--prebuilt` 可以收拢别处构建好的产物；有 readelf/ldd 时检查依赖与 `$ORIGIN` rpath；`--tar` 另出 tar.gz。

**third-party-licenses.py**：扫 `src/third_party/`（看哪些驱动 `#include` 了它）、各驱动 `static/*.libs`（静态链接需要的库）、`toolchain/linux-musl` 与 `toolchain/win-x64/mingw` 里的归档，再从仓库里提取版本和许可全文。无法自动确认的项写进 `THIRD_PARTY_UNRESOLVED*.md`；补全办法是把全文放进 `licenses/<键>.txt`。

## 实测状态（2026-11-27 起，最近更新 2026-12-07 新引擎，macOS 27.2 arm64）

| 路径 | 状态 |
|---|---|
| macOS 构建 + universal 合成 + icns + Info.plist + ad-hoc 签名 + zip + dmg | ✅ 实测（zhafantian：.app 17M、zip 6.6M、dmg 8.3M） |
| `codesign --verify --strict`、`hdiutil verify` | ✅ 通过 |
| **新引擎（2026-12-07）arm64 .app** | ✅ zhafantian（临时副本，见下）：`--smoke-strict` 窗口截图非空白，人工看过主菜单截图；.app 5.1M、zip 2.6M、dmg 2.7M |
| **新引擎 x86_64 切片** | ❌ Rosetta 下窗口白屏（Metal/GL/CPU 三种后端都白），离屏 ZPX1 正常；`--arch universal --smoke` 会在 x86_64 切片停下 |
| 新引擎 ZAN_SMOKE_SHOT（ZPX1）兜底 | ✅ `--no-screencapture` 下判定通过；白/渐变 ZPX1 样本判定正确 |
| 旧引擎（2026-11）universal 画面 | ✅ 当时实测 arm64 / Rosetta 都正常（已成历史） |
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

1. **（旧引擎，已成历史）交叉目标白屏**：2026-11 的 zanc 在 macOS 交叉链接时，只要用到 zan_gui 驱动，就无条件链入 `build/macos/<arch>/zanrt_gui.o`（`src/drivers/gui/gui_compat_mac.c` 兼容垫片）。垫片里空的 `zan_gui_present_full` 和假的 `event_seq/flag` 盖掉了 `libzan_gui.dylib` 的真实实现，导致白屏。当时用影子 ZAN_HOME 绕过。2026-12 新引擎不再导入 zan_gui 驱动，链接命令里已没有这个 .o（实测确认），问题消失；`build/macos/*/zanrt_gui.o` 文件虽然还在，但不会被链入。
2. **按裸文件名 dlopen（cwd 劫持）**：旧引擎的驱动会从**当前工作目录**加载同名 dylib。新引擎下框架一律按绝对路径加载，剩下的裸文件名只有两处兜底：`libGL.dylib`（仅当 `/System/Library/Frameworks/OpenGL.framework` 加载失败）和 common/steam 的 `libsteam_api.dylib`（先试 exe 同目录、`../Frameworks`，最后才用裸名）。风险已基本消除；冒烟仍在空目录里启动。
3. Windows/Linux 交叉编译不可用（见上表）：这两个平台目前都要在本机构建。
4. **新引擎 x86_64 切片白屏（2026-12-07，zan-lang 问题）**：universal 包的 x86_64 切片在 Apple 芯片的 Rosetta 下，窗口出现但始终空白：`ZAN_GUI_BACKEND=metal/gl/cpu` 都一样，arm64 的三种后端都正常，同一进程的离屏 `WritePixels` 画面正常。所以坏在 x86_64 的上屏（present）路径，不在绘制。怀疑是纯 Zan 的 `objc_msgSend` 在 x86_64 上传/返回结构体（`CGRect`、`stret`）的 ABI 差异，**未确认**；没有 Intel 真机，不知道真机上是否同样白。因此 `package-mac.sh` 默认改为 `--arch arm64`。zan-lang 修好后用 `--arch universal --smoke --smoke-strict` 验证（冒烟会逐切片检查）。
5. **zhafantian 在新引擎下需要改两处才能编过**（游戏仓库没改，这里只记录）：`src/view/Plat.zan` 的裸 `GuiHost` 报 E1019 歧义，要写成 `Game.Foundation.Gui.GuiHost`；`src/main.zan` 自带的 `Snap` 类 `DllImport("zan_gui")` 调 `zan_gui_window_snapshot`，链接失败，要改成空操作（巡演 `ZFT_TOUR` 因此不再出截图）。本次验证用的是 `/tmp` 里打了这两处补丁的副本，外加 ZAN_SMOKE_SHOT 钩子。

## 各游戏怎么重打 mac 包

```bash
# 新引擎默认：arm64；--smoke-strict 要求截图验证通过（需录屏权限，或游戏实现 ZAN_SMOKE_SHOT）
tools/release/package-mac.sh <游戏目录> --name … --bundle-id … --version … --icon … --dmg --smoke --smoke-strict
# 单独验一个已有的 .app
tools/release/smoke-mac.sh <X.app> --strict
```

- 游戏代码要改的：(1) 新引擎下编不过的先按 zan-lang 迁移改（裸 `GuiHost` 写全名，删掉 `DllImport("zan_gui")`）；(2) 建议加上面的 `ZAN_SMOKE_SHOT` 钩子（约 10 行），没有录屏权限的机器也能验证画面。不加也行，前提是打包机有录屏权限。
- 不再需要 `--native-link`。universal 等 zan-lang 修好 x86_64 上屏后再开。
- 旧引擎打的 .app（带 `libzan_gui.dylib` 的）一律按新引擎重打。

## 需要你自己准备的

- **Apple**：Apple Developer Program 会员（每年 99 美元）→ 在钥匙串里装好「Developer ID Application」证书；用 `xcrun notarytool store-credentials zan-notary --apple-id … --team-id …` 建公证配置（App 专用密码由你自己输入，脚本只用配置名）。
- **Steam**：Steamworks 合作伙伴账号（每个应用 100 美元 Steam Direct 费）、AppID、在后台建好各平台 depot 并记下 DepotID、配置启动选项、一个 steamcmd 构建账号；从后台下载 Steamworks SDK（`--steam-sdk` 指向其中的 `sdk/`）。
- **Windows 机器**：zan-lang Windows SDK、PowerShell 7、Git for Windows；可选 rcedit（版本资源）、代码签名证书（降低 SmartScreen 拦截）。
- **Linux 机器 / 容器**：在 Linux 上构建 zan-lang 与游戏（建议 Steam Runtime sniper SDK）。
- **许可补全**：`out/THIRD_PARTY_UNRESOLVED.md` 里列出的 FreeType/fontconfig/expat/mingw-w64/winpthreads/WebView2 全文与版本。
- **图标**：每个游戏一张 1024×1024 PNG；bundle id 换成你自己的反向域名。
