# SteamPipe 构建脚本模板

只生成 VDF，**不上传、不登录、不调用 steamcmd**。上传由你在自己的机器上执行。

| 文件 | 作用 |
|---|---|
| `app_build.vdf.template` | 应用级构建脚本：AppID、说明、Preview、SetLive、depot 列表 |
| `depot_build.vdf.template` | 单个 depot：内容根 + 全量映射 + 排除测试文件/打包副产物 |
| `make-vdf.sh` | 填模板 → `out/<游戏>/steam/app_build_<AppID>.vdf` 与 `depot_build_<DepotID>.vdf` |

```bash
# 先打好各平台包（内容根就是 package-*.sh 的输出目录）
./steam-depot/make-vdf.sh --game zhafantian --appid <AppID> \
    --depot-win <id> --depot-mac <id> --depot-linux <id> --preview
steamcmd +login <构建账号> +run_app_build "$PWD/out/zhafantian/steam/app_build_<AppID>.vdf" +quit
```

## 后台需要先配好的东西（Steamworks 合作伙伴后台）

1. **SteamPipe → Depots**：为每个平台建一个 depot，记下 DepotID；在 depot 设置里勾对应操作系统
   （Windows / macOS / Linux + SteamOS），Windows 选 64 位。
2. **安装 → 通用安装**：添加启动选项
   - Windows：`zhafantian.exe`
   - macOS：`炸翻天.app`（填 .app 目录名即可）
   - Linux：`zhafantian`；Steam Deck 在「Steam Play / Linux 运行时」里选 Steam Linux Runtime 3.0 (sniper)
3. **包裹（Packages）**：把这些 depot 加进商店包裹和开发者 comp 包裹，否则上传后自己也下载不到。
4. **构建账号**：建议单独建一个只有「编辑应用元数据 + 发布到 Steam」权限的 Steam 账号用于 steamcmd。

## 流程

1. `--preview` 生成并执行一次 `run_app_build`：只计算清单，`out/<游戏>/steam/output/` 里能看到
   每个 depot 要上传的文件列表，确认没有 `steam_appid.txt`、zip、dmg、调试文件。
2. 去掉 `--preview`、加 `--setlive beta`（先在后台建好 beta 分支）再跑一次，真正上传。
3. 在后台「构建」页确认后再手动设为 default 分支（脚本不允许直接设 default）。

## 注意

- **可执行权限**：macOS / Linux depot 请在 macOS / Linux 上上传，SteamPipe 会保留可执行位。
  从 Windows 上传 Mac/Linux 文件会丢失可执行位。
- **steam_appid.txt**：只在开发测试时用（`package-* --steam-appid`）；正式包别带。模板里的
  FileExclusion 会排除它，但 .app 内部那份是否被排除取决于 SteamPipe 的通配匹配，最稳妥是打正式包时不加该参数。
- **macOS 公证**：Steam 发行的 Mac 版同样要公证，否则 Gatekeeper 会拦（`package-mac.sh --sign ... --notarize ...`）。
- **默认 DepotID = AppID+1/+2/+3** 只是约定，务必改成后台的实际值。
