# 人工补全的许可证文本

`third-party-licenses.py` 无法从 zan-lang 仓库拿到全文的组件，在这里补：

- `<键>.txt`：许可证全文（从上游源码原样拷贝）
- `<键>.version`：版本号（一行）

键名见 `out/THIRD_PARTY_UNRESOLVED.md` 每节标题里的 `[键：...]`，例如
`freetype.txt`（FreeType 源码 `docs/FTL.TXT`）、`fontconfig.txt`（`COPYING`）、`expat.txt`（`COPYING`）、
`mingw_crt.txt`（`COPYING.MinGW-w64-runtime/COPYING.MinGW-w64-runtime.txt`）、`winpthreads.txt`、`webview2.txt`。

补完后重新运行 `python3 third-party-licenses.py --strict`，退出码 0 即全部确认。
