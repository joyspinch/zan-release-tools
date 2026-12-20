#!/usr/bin/env python3
"""生成发行用 THIRD_PARTY_NOTICES.txt

扫描 zan-lang 中会被静态链入（或随包分发）到游戏里的第三方代码：
  * src/third_party/            —— 驱动源码 #include 进来的单文件库 / 精简库
  * packages/**/drivers/<目标>/static/*.libs —— 驱动静态链接时要求的库
  * toolchain/<目标>/           —— 交叉链接用的 CRT / C++ 运行时归档

用法：
  python3 third-party-licenses.py [--targets mac,win,linux] [--zan-home DIR]
                                  [--out out/THIRD_PARTY_NOTICES.txt] [--strict]

输出：
  out/THIRD_PARTY_NOTICES.txt     —— 随游戏发行（package-*.sh 会自动带上）
  out/THIRD_PARTY_UNRESOLVED.md   —— 无法自动确认的项（版本未知 / 许可全文不在仓库 / 未知归档）
--strict：存在未确认项时退出码 2（适合放进发行前检查）。

只读扫描，不修改 zan-lang。
"""
from __future__ import annotations

import argparse
import datetime
import os
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent


@dataclass
class Component:
    key: str
    name: str
    spdx: str
    homepage: str
    version: str = "未知"
    used_by: set = field(default_factory=set)      # 驱动 / 运行时组件
    targets: set = field(default_factory=set)      # mac / win / linux
    license_text: str | None = None
    license_src: str = ""
    attribution: str = ""                          # 许可证要求放进文档的致谢语
    notes: list = field(default_factory=list)
    unresolved: list = field(default_factory=list)


def read(p: Path) -> str:
    return p.read_text(encoding="utf-8", errors="replace")


def strings_search(p: Path, pattern: bytes) -> list[str]:
    try:
        data = p.read_bytes()
    except OSError:
        return []
    return sorted({m.decode("latin-1") for m in re.findall(pattern, data)})


def header_block(text: str, start: str, end: str | None = None, strip_comment=True) -> str | None:
    i = text.find(start)
    if i < 0:
        return None
    j = text.find(end, i) if end else -1
    block = text[i:j if j > 0 else None]
    if strip_comment:
        lines = []
        for ln in block.splitlines():
            ln = re.sub(r"^\s*(/\*+|\*+/|\*|//)\s?", "", ln)
            lines.append(ln.rstrip())
        block = "\n".join(lines)
    return block.strip("\n")


# ---------------------------------------------------------------------------
# 已知组件表：键 = 识别名
# ---------------------------------------------------------------------------
def known_components() -> dict[str, Component]:
    C = Component
    return {c.key: c for c in [
        C("stb_image", "stb_image", "MIT OR Unlicense", "https://github.com/nothings/stb"),
        C("stb_vorbis", "stb_vorbis", "MIT OR Unlicense", "https://github.com/nothings/stb"),
        C("libwebp", "libwebp（仅解码子集）", "BSD-3-Clause", "https://chromium.googlesource.com/webm/libwebp"),
        C("nanosvg", "NanoSVG", "Zlib", "https://github.com/memononen/nanosvg"),
        C("freetype", "FreeType", "FTL OR GPL-2.0-or-later", "https://freetype.org",
          attribution="Portions of this software are copyright © <年份> The FreeType Project "
                      "(www.freetype.org). All rights reserved."),
        C("fontconfig", "Fontconfig", "HPND-sell-variant (MIT-like)", "https://www.freedesktop.org/wiki/Software/fontconfig/"),
        C("expat", "Expat", "MIT", "https://libexpat.github.io"),
        C("musl", "musl libc", "MIT", "https://musl.libc.org"),
        C("libcxx", "LLVM libc++", "Apache-2.0 WITH LLVM-exception", "https://libcxx.llvm.org"),
        C("libcxxabi", "LLVM libc++abi", "Apache-2.0 WITH LLVM-exception", "https://libcxx.llvm.org"),
        C("libunwind", "LLVM libunwind", "Apache-2.0 WITH LLVM-exception", "https://github.com/llvm/llvm-project"),
        C("zig_compiler_rt", "Zig compiler_rt", "MIT", "https://ziglang.org"),
        C("mingw_crt", "mingw-w64 运行时（CRT）", "ZPL-2.1 AND 公有领域 AND 其它（见 COPYING.MinGW-w64-runtime）", "https://www.mingw-w64.org"),
        C("winpthreads", "mingw-w64 winpthreads", "MIT AND BSD-3-Clause", "https://www.mingw-w64.org"),
        C("libgcc", "GCC 运行时库（libgcc / libgcc_eh / libsupc++）", "GPL-3.0-or-later WITH GCC-exception-3.1", "https://gcc.gnu.org"),
        C("webview2", "Microsoft Edge WebView2 Loader（WebView2Loader.dll）", "Microsoft WebView2 SDK License", "https://www.nuget.org/packages/Microsoft.Web.WebView2"),
    ]}


# Windows 系统 DLL 的导入库：只含导入桩，不含第三方代码，无需声明
WIN_IMPORT_LIBS = {
    "advapi32", "comdlg32", "dwmapi", "gdi32", "imm32", "kernel32", "msvcrt", "mswsock", "odbc32",
    "ole32", "oleaut32", "psapi", "setupapi", "shcore", "shell32", "user32", "uuid", "version",
    "winmm", "ws2_32", "rpcrt4", "moldname",
}
# 系统自带、不随游戏分发的库（链接名）
SYSTEM_LINK_NAMES = {"m", "dl", "pthread", "objc", "c", "rt"}


class Scanner:
    def __init__(self, zan: Path, targets: set[str]):
        self.zan = zan
        self.targets = targets
        self.comps = known_components()
        self.unknown: list[str] = []

    def use(self, key: str, target: str, by: str):
        c = self.comps[key]
        c.targets.add(target)
        c.used_by.add(by)

    # -- src/third_party：看哪些驱动 #include 了它们 ------------------------
    def scan_third_party(self):
        tp = self.zan / "src" / "third_party"
        if not tp.is_dir():
            self.unknown.append(f"找不到 {tp}")
            return
        drivers_dir = self.zan / "src" / "drivers"
        includes: dict[str, set[str]] = {}
        for src in drivers_dir.rglob("*"):
            if src.suffix not in {".c", ".m", ".cpp", ".h"} or not src.is_file():
                continue
            for m in re.finditer(r'#\s*include\s*"[^"]*third_party/([^/"]+)', read(src)):
                includes.setdefault(m.group(1), set()).add(src.parent.name)
        mapping = {"stb_image.h": "stb_image", "stb_vorbis.c": "stb_vorbis",
                   "libwebp": "libwebp", "nanosvg": "nanosvg"}
        driver_names = {"image": "zan_image", "audio": "zan_audio", "gui": "zan_gui",
                        "video": "zan_video", "game": "zan_game"}
        for entry in sorted(tp.iterdir()):
            key = mapping.get(entry.name)
            users = includes.get(entry.name, set())
            if key is None:
                self.unknown.append(f"src/third_party/{entry.name}：未在已知组件表中，需人工确认许可证"
                                    + (f"（被 {', '.join(sorted(users))} 引用）" if users else ""))
                continue
            if not users:
                self.comps[key].notes.append("当前没有驱动源码 #include 它（可能未链入）")
            for t in self.targets:
                for u in users:
                    self.use(key, t, driver_names.get(u, u))
        self._fill_third_party_texts(tp)

    def _fill_third_party_texts(self, tp: Path):
        c = self.comps["stb_image"]
        if (tp / "stb_image.h").exists():
            t = read(tp / "stb_image.h")
            m = re.search(r"stb_image - v([\d.]+)", t)
            c.version = m.group(1) if m else c.version
            c.license_text = header_block(t, "This software is available under 2 licenses")
            c.license_src = "src/third_party/stb_image.h 末尾许可段"
        c = self.comps["stb_vorbis"]
        if (tp / "stb_vorbis.c").exists():
            t = read(tp / "stb_vorbis.c")
            m = re.search(r"v(\d+\.\d+)\s*-\s*public domain", t)
            c.version = m.group(1) if m else c.version
            c.license_text = header_block(t, "This software is available under 2 licenses")
            c.license_src = "src/third_party/stb_vorbis.c 末尾许可段"
        c = self.comps["libwebp"]
        if (tp / "libwebp" / "COPYING").exists():
            c.license_text = read(tp / "libwebp" / "COPYING").strip()
            c.license_src = "src/third_party/libwebp/COPYING"
            m = re.search(r"libwebp v([\d.]+)", read(tp / "libwebp" / "README.md"))
            c.version = m.group(1) if m else c.version
            if not (tp / "libwebp" / "PATENTS").exists():
                c.notes.append("上游另有 PATENTS（Google 专利授权）文件，仓库精简版未携带；不是署名义务，可选附带")
        c = self.comps["nanosvg"]
        if (tp / "nanosvg" / "nanosvg.h").exists():
            t = read(tp / "nanosvg" / "nanosvg.h")
            c.license_text = header_block(t, "Copyright (c) 2013-14 Mikko Mononen", "*/")
            c.license_src = "src/third_party/nanosvg/nanosvg.h 文件头"
            c.version = "未标注版本（vendored 快照）"

    # -- 驱动静态库清单 *.libs ---------------------------------------------
    def scan_driver_libs(self):
        plat_dirs = {"mac": ["macos-arm64", "macos-x64"], "win": ["win-x64"], "linux": ["linux-x64"]}
        for t in sorted(self.targets):
            for plat in plat_dirs[t]:
                pkg_roots = [d for d in (self.zan / "packages", self.zan.parent / "zan-packages-split") if d.is_dir()]
                for libs in [p for r in pkg_roots for p in r.glob(f"**/drivers/{plat}/static/*.libs")]:
                    drv = libs.stem
                    names = []
                    for line in read(libs).splitlines():
                        names += line.split("#", 1)[0].split()
                    for name in names:
                        if name.startswith("@framework/"):
                            continue
                        if name.startswith("zan_") or name in SYSTEM_LINK_NAMES or name in WIN_IMPORT_LIBS:
                            continue
                        if name in ("freetype", "fontconfig"):
                            self.use(name, t, drv)
                            if name == "fontconfig":
                                self.use("expat", t, "fontconfig")   # fontconfig 依赖 expat 解析 XML
                            continue
                        self.unknown.append(f"{libs.name}：链接库 -l{name} 未在已知组件表中")
                # WebView2Loader.dll：Zan.Gui 用到 WebView 组件时随 exe 分发
                if t == "win":
                    for b in [p for r in pkg_roots for p in r.glob(f"**/drivers/{plat}/*.bundle")]:
                        if "WebView2Loader.dll" in read(b):
                            c = self.comps["webview2"]
                            c.targets.add(t)
                            c.used_by.add(f"{b.stem}（仅当游戏用到 WebView 组件）")

    # -- toolchain 归档 -----------------------------------------------------
    def scan_toolchain(self):
        tc = self.zan / "toolchain"
        if "linux" in self.targets:
            d = tc / "linux-musl"
            amap = {"libc.a": "musl", "crt1.o": "musl", "libc++.a": "libcxx", "libc++abi.a": "libcxxabi",
                    "libunwind.a": "libunwind", "libcompiler_rt.a": "zig_compiler_rt",
                    "libfreetype.a": "freetype", "libfontconfig.a": "fontconfig", "libexpat.a": "expat"}
            lic = {"musl": "COPYRIGHT-musl.txt", "libcxx": "LICENSE-libcxx.txt",
                   "libcxxabi": "LICENSE-libcxxabi.txt", "libunwind": "LICENSE-libunwind.txt",
                   "zig_compiler_rt": "LICENSE-Zig.txt"}
            if d.is_dir():
                for f in sorted(d.iterdir()):
                    key = amap.get(f.name)
                    if key:
                        # libc++ 归档在 linux-x64 交叉链接里只有 C++ ABI / unwind 被拉入；全列出偏保守
                        if key not in ("freetype", "fontconfig", "expat"):
                            self.use(key, "linux", "Linux 交叉链接运行时（toolchain/linux-musl）")
                    elif f.suffix in (".a",) and not f.name.startswith(("libzan", "libgcc")):
                        self.unknown.append(f"toolchain/linux-musl/{f.name}：未知归档")
                for key, fn in lic.items():
                    if (d / fn).exists():
                        c = self.comps[key]
                        c.license_text = read(d / fn).strip()
                        c.license_src = f"toolchain/linux-musl/{fn}"
                readme = d / "README.md"
                if readme.exists():
                    m = re.search(r"Zig\**\s+\**(\d+\.\d+\.\d+)", read(readme))
                    if m:
                        for k in ("libcxx", "libcxxabi", "libunwind", "zig_compiler_rt", "musl"):
                            self.comps[k].version = f"随 Zig {m.group(1)}"
                exp = strings_search(d / "libexpat.a", rb"expat_\d+\.\d+\.\d+")
                if exp:
                    self.comps["expat"].version = exp[0].split("_", 1)[1]
                if (d / "libgcc.a").exists():
                    self.comps["libgcc"].notes.append("toolchain/linux-musl 里也有 libgcc.a（Zig 生成，按需拉入）")
        if "win" in self.targets:
            d = tc / "win-x64" / "mingw" / "lib"
            if d.is_dir():
                for f in sorted(d.iterdir()):
                    n = f.name
                    base = re.sub(r"^lib|\.a$", "", n)
                    if base in WIN_IMPORT_LIBS:
                        continue
                    if n in ("crt2.o", "crtbegin.o", "crtend.o", "libmingw32.a", "libmingwex.a"):
                        self.use("mingw_crt", "win", "Windows 链接运行时（toolchain/win-x64/mingw）")
                    elif n == "libwinpthread.a":
                        self.use("winpthreads", "win", "Windows 链接运行时（toolchain/win-x64/mingw）")
                    elif n in ("libgcc.a", "libgcc_eh.a", "libsupc++.a"):
                        self.use("libgcc", "win", "Windows 链接运行时（toolchain/win-x64/mingw）")
                    else:
                        self.unknown.append(f"toolchain/win-x64/mingw/lib/{n}：未知归档")
                gcc = strings_search(d / "libgcc.a", rb"GCC: \([^)]*\) [\d.]+")
                if gcc:
                    self.comps["libgcc"].version = gcc[-1].split(") ", 1)[-1] + "（MSYS2 构建）"
                    self.comps["mingw_crt"].version = "MSYS2 构建，具体版本未知"
                    self.comps["winpthreads"].version = "MSYS2 构建，具体版本未知"

    # -- 汇总未确认项 -------------------------------------------------------
    def finalize(self):
        override = HERE / "licenses"
        for c in self.comps.values():
            if not c.targets:
                continue
            # 人工补全：licenses/<键>.txt = 许可证全文，licenses/<键>.version = 版本号
            if (override / f"{c.key}.txt").exists():
                c.license_text = read(override / f"{c.key}.txt").strip()
                c.license_src = f"tools/release/licenses/{c.key}.txt"
                c.manual = True
            if (override / f"{c.key}.version").exists():
                c.version = read(override / f"{c.key}.version").strip()
            if c.version.startswith("未知") or "版本未知" in c.version:
                c.unresolved.append("版本无法从仓库自动确认")
            if c.license_text is None:
                c.unresolved.append("许可证全文不在 zan-lang 仓库中，需从上游源码拷贝")
        fixed = {
            "freetype": "按 FTL 授权（FTL/GPLv2 二选一，选 FTL）：须附 docs/FTL.TXT 全文，并在游戏文档/制作人员名单里"
                        "放「署名」那句致谢语（把 <年份> 换成 FreeType 版本年份）；版本需向 zan-lang 维护者确认"
                        " toolchain/linux-musl/libfreetype.a 的来源",
            "fontconfig": "需从 fontconfig 源码拷 COPYING 全文",
            "expat": "需从 expat 源码拷 COPYING 全文（MIT，含 Clark Cooper / Expat maintainers 版权行）",
            "mingw_crt": "需拷 mingw-w64 的 COPYING.MinGW-w64-runtime/COPYING.MinGW-w64-runtime.txt；"
                         "多数文件是公有领域，个别文件（如 gdtoa、某些 math）带 BSD/MIT 署名要求",
            "winpthreads": "需拷 mingw-w64-libraries/winpthreads/COPYING",
            "webview2": "仅在游戏使用 WebView 组件、exe 旁出现 WebView2Loader.dll 时适用；"
                        "其分发条款见 WebView2 NuGet 包内 LICENSE.txt，需从包里拷出",
        }
        for k, msg in fixed.items():
            c = self.comps[k]
            if c.targets and not getattr(c, "manual", False):
                c.unresolved.append(msg)
        # libgcc 由 FALLBACK_TEXT 说明运行库例外，不需要全文
        lg = self.comps["libgcc"]
        lg.unresolved = [u for u in lg.unresolved if "全文" not in u]


PLATFORM_LABEL = {"mac": "macOS", "win": "Windows", "linux": "Linux/SteamOS"}

FALLBACK_TEXT = {
    "libgcc": "GCC Runtime Library Exception, version 3.1 —— 使用 GCC 编译得到的目标代码可以按任意条款分发，"
              "libgcc / libsupc++ 以该例外授权，二进制分发无需附带 GPL 文本。\n"
              "全文：https://www.gnu.org/licenses/gcc-exception-3.1.html",
}


def render(scan: Scanner, out: Path, unresolved_out: Path) -> int:
    used = [c for c in scan.comps.values() if c.targets]
    used.sort(key=lambda c: c.name.lower())
    today = datetime.date.today().isoformat()
    L = []
    L.append("THIRD-PARTY SOFTWARE NOTICES / 第三方软件声明")
    L.append("=" * 72)
    L.append("本游戏使用 Zan 编程语言开发。游戏程序中包含下列第三方组件，")
    L.append("它们按各自的许可证授权；以下为要求随二进制分发的版权声明与许可证文本。")
    L.append("This game includes the third-party components listed below, each")
    L.append("licensed under its own terms reproduced here.")
    L.append("")
    L.append(f"适用平台：{', '.join(PLATFORM_LABEL[t] for t in sorted(scan.targets))}    生成日期：{today}")
    L.append("Zan 运行时 / 标准库：按 Zan Community Source License 第 3 条「运行时与产物例外」，")
    L.append("编译产物不视为衍生作品，无需在此列出（仅作说明）。")
    L.append("")
    L.append("目录 / Contents")
    for i, c in enumerate(used, 1):
        L.append(f"  {i:2d}. {c.name} — {c.spdx}")
    L.append("")
    for i, c in enumerate(used, 1):
        L.append("-" * 72)
        L.append(f"{i}. {c.name}")
        L.append(f"   版本 Version : {c.version}")
        L.append(f"   许可 License : {c.spdx}")
        L.append(f"   主页 Homepage: {c.homepage}")
        L.append(f"   平台 Platform: {', '.join(PLATFORM_LABEL[t] for t in sorted(c.targets))}")
        L.append(f"   用于 Used by : {', '.join(sorted(c.used_by))}")
        if c.attribution:
            L.append(f"   署名 Credit  : {c.attribution}")
        L.append("")
        text = c.license_text or FALLBACK_TEXT.get(c.key)
        if text:
            L.append(text)
        else:
            L.append(f"[待补：{c.name} 许可证全文 —— 见 THIRD_PARTY_UNRESOLVED.md]")
        L.append("")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\n".join(L) + "\n", encoding="utf-8")

    U = [f"# 第三方许可：无法自动确认的项（{today}）", "",
         "THIRD_PARTY_NOTICES.txt 已生成，但下列项需要人工补全后才能作为最终发行版本。",
         "补全方法：把许可证全文放到 tools/release/licenses/<键>.txt、版本号放到 <键>.version，重新运行本脚本。", ""]
    n = 0
    for c in used:
        if c.unresolved:
            U.append(f"## {c.name}　[键：{c.key}]（{', '.join(PLATFORM_LABEL[t] for t in sorted(c.targets))}）")
            for u in c.unresolved:
                U.append(f"- {u}")
                n += 1
            for note in c.notes:
                U.append(f"- 备注：{note}")
            U.append("")
    if scan.unknown:
        U.append("## 未识别的文件 / 链接库")
        for u in scan.unknown:
            U.append(f"- {u}")
            n += 1
        U.append("")
    U += ["## 不需要声明的项（已核对）",
          "- macOS：系统 libc++ / libSystem / Cocoa 等框架由系统提供，不随游戏分发。",
          "- Windows：kernel32/user32/gdi32 等导入库只含系统 DLL 的导入桩。",
          "- Steamworks（steam_api64.dll / libsteam_api.*）：按 Steamworks SDK 访问协议随游戏分发，无需署名。",
          "- Zan 运行时 / 标准库 / 驱动自研部分：ZCSL 第 3 条产物例外。", ""]
    unresolved_out.write_text("\n".join(U), encoding="utf-8")
    return n


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--targets", default="mac,win,linux")
    ap.add_argument("--zan-home", default=os.environ.get("ZAN_HOME", str((HERE.parent.parent.parent / "zan-lang") if (HERE.parent.parent.parent / "zan-lang").is_dir() else (Path.home() / "Desktop" / "zan-lang"))))
    ap.add_argument("--out", default=str(HERE / "out" / "THIRD_PARTY_NOTICES.txt"))
    ap.add_argument("--strict", action="store_true")
    a = ap.parse_args()
    targets = {t.strip() for t in a.targets.split(",") if t.strip()}
    bad = targets - set(PLATFORM_LABEL)
    if bad:
        ap.error(f"未知目标：{', '.join(bad)}（可选 mac,win,linux）")
    zan = Path(a.zan_home).expanduser()
    if not (zan / "src").is_dir():
        ap.error(f"找不到 zan-lang：{zan}")
    def run(ts: set[str]) -> Scanner:
        sc = Scanner(zan, ts)
        sc.scan_third_party()
        sc.scan_driver_libs()
        sc.scan_toolchain()
        sc.finalize()
        return sc
    out = Path(a.out)
    # 每个平台单独一份（package-*.sh 优先用对应平台的那份），再出一份合并版
    for t in sorted(targets):
        sc = run({t})
        po = out.with_name(f"{out.stem}-{t}{out.suffix}")
        pn = render(sc, po, out.with_name(f"THIRD_PARTY_UNRESOLVED-{t}.md"))
        print(f"[licenses] {PLATFORM_LABEL[t]}: {sum(1 for c in sc.comps.values() if c.targets)} 个组件，"
              f"未确认 {pn} 项 → {po.name}")
    s = run(targets)
    unres = out.with_name("THIRD_PARTY_UNRESOLVED.md")
    n = render(s, out, unres)
    used = sorted(c.name for c in s.comps.values() if c.targets)
    print(f"[licenses] {len(used)} 个组件 → {out}")
    for name in used:
        print(f"  - {name}")
    print(f"[licenses] 无法自动确认 {n} 项 → {unres}")
    return 2 if (a.strict and n) else 0


if __name__ == "__main__":
    sys.exit(main())
