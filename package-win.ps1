<#
.SYNOPSIS
  打包 Windows x64 版，整理成 Steam depot 目录（所有游戏共用）。

.DESCRIPTION
  用法（PowerShell 7+）：
    pwsh tools/release/package-win.ps1 -Game zhafantian -Version 1.0.0 -Name 炸翻天 `
         [-Icon icon.png] [-Company "你的工作室"] [-Copyright "© 2026 ..."] `
         [-SteamSdk D:\steamworks\sdk] [-SteamAppId 480] [-Zip]
    pwsh tools/release/package-win.ps1 -Game zhafantian -Version 1.0.0 -Prebuilt D:\out\zhafantian

  构建：
    * Windows 宿主：用 Git Bash 跑游戏自己的 build.sh（ZAN_HOME 指向 Windows 版 zan-lang SDK，
      zanc 本机目标就是 win-x64）。build.sh 的 OUT= 指到临时目录，绝不写回游戏目录。
    * macOS / Linux 宿主（装了 pwsh 时）：build.sh + --target win-x64 交叉编译。
      【当前不可用】2026-11-27 在 macOS 上用等价命令实测，zan-lang 的 Zan.Gui Win32 后端在交叉
      目标下编译失败（Win32Shell.Present.zan: AtomicInt 没有 NativeStore），需要 zan-lang 修复；
      在此之前请在 Windows 上本机构建，或用 -Prebuilt 收拢 Windows 机器上构建好的产物。

  图标：zanc 原生支持 --icon（PNG/ICO 都可），本脚本把 -Icon 透传给 zanc。
  版本资源（VERSIONINFO：文件版本/产品名/公司/版权）：zanc 不支持生成。
    本脚本在 PATH 里找到 rcedit（https://github.com/electron/rcedit，需自行下载）时会写入；
    找不到就跳过并警告——Steam 不强制要求版本资源，但资源管理器"详细信息"页会是空的。

  实测状态：【未实测】本机（macOS）没有 pwsh，Windows 宿主路径需要在 Windows 上跑一次验证。
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)] [string] $Game,
  [Parameter(Mandatory)] [string] $Version,
  [string] $Name,
  [string] $Exe,
  [string] $Icon,
  [string] $Company = "",
  [string] $Copyright = "",
  [string] $Prebuilt,
  [string] $SteamSdk,
  [string] $SteamAppId,
  [string[]] $Extra = @(),
  [string[]] $BuildArg = @(),
  [string] $Out,
  [switch] $Zip
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Log($m)  { Write-Host "[release] $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "[release] 警告：$m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[release] 错误：$m" -ForegroundColor Red; exit 1 }

$ReleaseDir = $PSScriptRoot
if (-not (Test-Path $Game -PathType Container)) { Die "游戏目录不存在：$Game" }
$GameDir = (Resolve-Path $Game).Path
$GameId  = Split-Path $GameDir -Leaf
if (-not $Exe)  { $Exe = $GameId }
if (-not $Name) { $Name = $GameId }
if ($Version -notmatch '^\d+\.\d+\.\d+(\.\d+)?$') { Die "版本号必须是 x.y.z：$Version" }
$FileVersion = if ($Version.Split('.').Count -eq 3) { "$Version.0" } else { $Version }
if (-not $Out) { $Out = Join-Path $ReleaseDir "out/$GameId/depot-win64" }
$Work = Join-Path ([IO.Path]::GetTempPath()) ("zan-release-win-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $Work | Out-Null

try {
  # ---------------------------------------------------------------- 构建
  if ($Prebuilt) {
    $Src = (Resolve-Path $Prebuilt).Path
    if (-not (Test-Path (Join-Path $Src "$Exe.exe"))) { Die "$Src 下没有 $Exe.exe" }
  } else {
    $Src = Join-Path $Work 'build'
    New-Item -ItemType Directory -Force -Path $Src | Out-Null
    $bash = Get-Command bash -ErrorAction SilentlyContinue
    if (-not $bash) { Die "找不到 bash（Windows 上请安装 Git for Windows，build.sh 需要 Git Bash）" }
    $zanArgs = @('--publish', '--link-mode', 'static')
    if (-not $IsWindows) { $zanArgs += @('--target', 'win-x64') }
    if ($Icon) {
      if (-not (Test-Path $Icon)) { Die "图标不存在：$Icon" }
      $zanArgs += @('--icon', (Resolve-Path $Icon).Path)
    } else {
      $zanArgs += '--no-icon'
    }
    $zanArgs += $BuildArg
    $outExe = Join-Path $Src "$Exe.exe"
    $logDir = Join-Path $ReleaseDir 'out/logs'
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $logFile = Join-Path $logDir "$GameId-win64.log"
    Log "构建 $GameId → $outExe （zanc 额外参数：$($zanArgs -join ' ')）"
    # Git Bash 下路径用正斜杠
    $env:OUT = $outExe -replace '\\', '/'
    & $bash.Source (Join-Path $GameDir 'build.sh').Replace('\', '/') @zanArgs *> $logFile
    $rc = $LASTEXITCODE
    Remove-Item Env:OUT
    if ($rc -ne 0 -or -not (Test-Path $outExe)) {
      Get-Content $logFile -Tail 25 | Write-Host
      Die "构建失败，完整日志：$logFile"
    }
  }

  # ---------------------------------------------------------------- PE 校验
  $bytes = [IO.File]::ReadAllBytes((Join-Path $Src "$Exe.exe"))
  $pe = [BitConverter]::ToInt32($bytes, 0x3C)
  $machine = [BitConverter]::ToUInt16($bytes, $pe + 4)
  if ($machine -ne 0x8664) { Die ("$Exe.exe 不是 x64 PE（Machine=0x{0:X4}）" -f $machine) }

  # ---------------------------------------------------------------- 组装 depot
  if (Test-Path $Out) { Remove-Item -Recurse -Force $Out }
  New-Item -ItemType Directory -Force -Path $Out | Out-Null
  Copy-Item (Join-Path $Src "$Exe.exe") $Out
  # --link-mode shared 或驱动没能静态链入时，zanc 会把 DLL 拷到 exe 旁
  Get-ChildItem $Src -Filter *.dll -ErrorAction SilentlyContinue | Copy-Item -Destination $Out
  if ($SteamSdk) {
    $dll = Join-Path $SteamSdk 'redistributable_bin/win64/steam_api64.dll'
    if (-not (Test-Path $dll)) { Die "Steamworks SDK 中找不到 $dll" }
    Copy-Item $dll $Out
  }
  if ($SteamAppId) {
    if ($SteamAppId -notmatch '^\d+$') { Die "-SteamAppId 必须是数字" }
    Set-Content -Path (Join-Path $Out 'steam_appid.txt') -Value $SteamAppId -NoNewline
    Warn "已写入 steam_appid.txt（仅供测试；正式 depot 不要带）"
  }
  foreach ($e in $Extra) { Copy-Item $e $Out }
  $notices = Join-Path $ReleaseDir 'out/THIRD_PARTY_NOTICES-win.txt'
  if (-not (Test-Path $notices)) { $notices = Join-Path $ReleaseDir 'out/THIRD_PARTY_NOTICES.txt' }
  if (Test-Path $notices) { Copy-Item $notices (Join-Path $Out 'THIRD_PARTY_NOTICES.txt') } else { Warn "还没有生成 THIRD_PARTY_NOTICES.txt（先跑 python3 third-party-licenses.py）" }

  # ---------------------------------------------------------------- 版本资源（可选，rcedit）
  $rcedit = Get-Command rcedit -ErrorAction SilentlyContinue
  if (-not $rcedit) { $rcedit = Get-Command rcedit-x64 -ErrorAction SilentlyContinue }
  $target = Join-Path $Out "$Exe.exe"
  if ($rcedit) {
    $rcArgs = @($target,
      '--set-file-version', $FileVersion,
      '--set-product-version', $Version,
      '--set-version-string', 'ProductName', $Name,
      '--set-version-string', 'FileDescription', $Name,
      '--set-version-string', 'OriginalFilename', "$Exe.exe",
      '--set-version-string', 'InternalName', $Exe)
    if ($Company)   { $rcArgs += @('--set-version-string', 'CompanyName', $Company) }
    if ($Copyright) { $rcArgs += @('--set-version-string', 'LegalCopyright', $Copyright) }
    & $rcedit.Source @rcArgs
    if ($LASTEXITCODE -ne 0) { Die "rcedit 失败" }
    Log "已写入版本资源 $FileVersion"
  } else {
    Warn "未找到 rcedit：跳过 VERSIONINFO（zanc 不支持生成版本资源）"
  }

  # ---------------------------------------------------------------- 代码签名（可选，未实现）
  # Steam 不要求 Authenticode 签名；若要签（减少 SmartScreen 拦截），在此处用
  # signtool sign /fd sha256 /tr http://timestamp.digicert.com /td sha256 /a "$target"
  # 证书由用户自行购买并安装，本脚本不处理。

  if ($Zip) {
    $zipPath = Join-Path (Split-Path $Out) "$GameId-$Version-win64.zip"
    if (Test-Path $zipPath) { Remove-Item $zipPath }
    Compress-Archive -Path (Join-Path $Out '*') -DestinationPath $zipPath
    Log "zip：$zipPath"
  }
  $size = (Get-ChildItem $Out -Recurse | Measure-Object Length -Sum).Sum / 1MB
  Log ("depot 目录：$Out （{0:N1} MB）" -f $size)
  Log "Steamworks 后台：启动选项 = $Exe.exe，操作系统 = Windows，64 位"
}
finally {
  Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}
