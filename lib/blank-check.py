#!/usr/bin/env python3
"""判断截图是否"空白"（全白/全黑/单色）。不依赖 PIL：
  * ZPX1（Canvas.WritePixels 离屏截图：'ZPX1' + x,y,w,h,bpp 五个 LE32 + BGRA 像素）直接读；
  * PNG / BMP 等用 macOS 自带 sips 转 BMP 再采样。

用法：blank-check.py <png>...   每张输出一行：<文件> blank|ok dominant=<占比> colors=<颜色数>
退出码：0 = 至少一张非空白；1 = 全部空白；2 = 没有可读图片
"""
import os
import struct
import subprocess
import sys
import tempfile


def tally(get, w, h):
    counts = {}
    n = 0
    step = max(1, min(w, h) // 120)          # 约 120×N 个采样点
    for y in range(0, h, step):
        for x in range(0, w, step):
            b, g, r = get(x, y)
            # 量化到 5 bit，抹掉抗锯齿/抖动噪声
            key = (b >> 3, g >> 3, r >> 3)
            counts[key] = counts.get(key, 0) + 1
            n += 1
    if n == 0:
        return None
    return max(counts.values()) / n, len(counts)


def sample_zpx(data: bytes):
    if len(data) < 24:
        return None
    _x, _y, w, h, bpp = struct.unpack_from("<5I", data, 4)
    if bpp != 4 or w <= 0 or h <= 0 or len(data) < 24 + w * h * 4:
        return None
    def get(x, y):
        i = 24 + (y * w + x) * 4
        return data[i], data[i + 1], data[i + 2]
    return tally(get, w, h)


def sample(png: str):
    with open(png, "rb") as fh:
        head = fh.read(4)
    if head == b"ZPX1":
        return sample_zpx(open(png, "rb").read())
    with tempfile.TemporaryDirectory() as td:
        bmp = os.path.join(td, "x.bmp")
        r = subprocess.run(["sips", "-s", "format", "bmp", png, "--out", bmp],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if r.returncode != 0 or not os.path.exists(bmp):
            return None
        data = open(bmp, "rb").read()
    off = struct.unpack_from("<I", data, 10)[0]
    w, h = struct.unpack_from("<ii", data, 18)
    bpp = struct.unpack_from("<H", data, 28)[0]
    if bpp not in (24, 32) or w <= 0:
        return None
    h = abs(h)
    bpp_b = bpp // 8
    row = (w * bpp_b + 3) & ~3
    def get(x, y):
        i = off + y * row + x * bpp_b
        return data[i], data[i + 1], data[i + 2]
    return tally(get, w, h)


def main(argv):
    files = argv[1:]
    good = readable = 0
    for f in files:
        s = sample(f)
        if s is None:
            print(f"{f} unreadable")
            continue
        readable += 1
        dom, ncol = s
        blank = dom >= 0.985 or ncol <= 3
        good += 0 if blank else 1
        print(f"{f} {'blank' if blank else 'ok'} dominant={dom:.3f} colors={ncol}")
    if readable == 0:
        return 2
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
