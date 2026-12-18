# /// script
# requires-python = ">=3.10"
# dependencies = ["fonttools>=4.40"]
# ///
"""Nerd Font のアイコンを plane 15/16 の私用領域に写した予備フォントを作る。

LLM の応答では U+E000-F8FF (BMP の私用領域) の字が出力から抜け落ちることがある。
一方 U+F0000 以降の字は残る。そこで元のフォントのアイコンを次の位置に割り当てる:

- 単色: U+FE000-FF8FF (= BMP の私用領域の文字コード + 0xF0000)
- plane 16: U+10xxxx (xxxx = 元の文字コードの下 4 桁)
  - BMP の私用領域 (U+E000-F8FF) → U+10E000-10F8FF
  - Material Design (U+F0001-F1AF0) → U+100001-101AF0
  - COLOR_ICONS に挙げたアイコンは、ここだけ色付き (COLR/CPAL v0) にする

主フォントの後ろの予備フォント (WezTerm の font_with_fallback) として使う。
元のフォントのライセンス (OFL の予約フォント名・アイコンの CC BY 等) があるため、
生成物は配布せず、各環境で生成する。

usage: uv run nerd-pua-astral.py [SOURCE_TTF] [OUT_TTF]
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

from fontTools import subset
from fontTools.colorLib.builder import buildCOLR, buildCPAL
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont, newTable
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable

FAMILY = "Nerd PUA Astral"
PS_NAME = "NerdPUAAstral-Regular"
BMP_PUA = range(0xE000, 0xF900)
MD_PUA = range(0xF0001, 0xF1AF1)
MONO_OFFSET = 0xF0000

# 色付きにするアイコン: 元の文字コード → 下から順に重ねる層 (形, 色 #RRGGBB)
#   glyph: アイコンそのもの / outer: アイコンの一番外側の輪郭を塗りつぶした形 (くり抜きの下地)
COLOR_ICONS: dict[int, list[tuple[str, str]]] = {
    0xF2FB: [("outer", "#FFFFFF"), ("glyph", "#06C755")],  # fa-line: 白い吹き出し + 緑
    0xF1FF: [("glyph", "#5865F2")],  # fa-discord
    0xF02AB: [("glyph", "#EA4335")],  # md-gmail
}

DEFAULT_SOURCE = (
    Path(os.environ.get("LOCALAPPDATA", ""))
    / "Microsoft/Windows/Fonts/HackGenConsoleNF-Regular.ttf"
)
DEFAULT_OUT = Path(__file__).resolve().parent.parent / "wezterm/fonts/NerdPUAAstral-Regular.ttf"


def plane16(cp: int) -> int:
    return 0x100000 | (cp & 0xFFFF)


def rgba(hex_color: str) -> tuple[float, float, float, float]:
    h = hex_color.lstrip("#")
    return (int(h[0:2], 16) / 255, int(h[2:4], 16) / 255, int(h[4:6], 16) / 255, 1.0)


def contours(font: TTFont, glyph_name: str) -> list[list[tuple[str, tuple]]]:
    rec = DecomposingRecordingPen(font.getGlyphSet())
    font.getGlyphSet()[glyph_name].draw(rec)
    out, cur = [], []
    for op, args in rec.value:
        cur.append((op, args))
        if op in ("closePath", "endPath"):
            out.append(cur)
            cur = []
    return out


def to_glyph(ops: list[tuple[str, tuple]]):
    pen = TTGlyphPen(None)
    for op, args in ops:
        getattr(pen, op)(*args)
    return pen.glyph()


def outer_contour(font: TTFont, glyph_name: str) -> list[tuple[str, tuple]]:
    def area(c):
        bp = BoundsPen(None)
        for op, args in c:
            getattr(bp, op)(*args)
        x0, y0, x1, y1 = bp.bounds or (0, 0, 0, 0)
        return (x1 - x0) * (y1 - y0)

    return max(contours(font, glyph_name), key=area)


def add_color_glyphs(font: TTFont, cmap: dict[int, str], mapping: dict[int, str]) -> int:
    targets = {cp: layers for cp, layers in COLOR_ICONS.items() if cp in cmap}
    for cp in COLOR_ICONS.keys() - targets.keys():
        print(f"warning: U+{cp:04X} not in source font, left uncolored", file=sys.stderr)
    if not targets:
        return 0

    glyf, hmtx = font["glyf"], font["hmtx"]
    new: dict[str, object] = {}
    adv: dict[str, tuple[int, int]] = {}
    palette: list[str] = []
    layers_by_base: dict[str, list[tuple[str, int]]] = {}
    for cp, layers in targets.items():
        src = cmap[cp]
        all_ops = [op for c in contours(font, src) for op in c]
        # 色を描けない環境では基底グリフの輪郭が単色で出るので、元と同じ形にする
        base = f"{src}.color"
        new[base] = to_glyph(all_ops)
        adv[base] = hmtx[src]
        built = []
        for shape, color in layers:
            if color not in palette:
                palette.append(color)
            if shape == "glyph":
                layer_name = src
            elif shape == "outer":
                layer_name = f"{src}.outer"
                new[layer_name] = to_glyph(outer_contour(font, src))
                adv[layer_name] = hmtx[src]
            else:
                raise SystemExit(f"unknown layer shape: {shape}")
            built.append((layer_name, palette.index(color)))
        layers_by_base[base] = built
        mapping[plane16(cp)] = base

    order = font.getGlyphOrder() + list(new)
    font.setGlyphOrder(order)
    glyf.glyphOrder = order
    for g, glyph in new.items():
        glyf[g] = glyph
        hmtx[g] = adv[g]
    font["COLR"] = buildCOLR(layers_by_base, version=0)
    font["CPAL"] = buildCPAL([[rgba(c) for c in palette]])
    return len(targets)


def build(src: Path, out: Path) -> tuple[int, int]:
    font = TTFont(src)
    cmap = font.getBestCmap()
    bmp = {cp: g for cp, g in cmap.items() if cp in BMP_PUA}
    md = {cp: g for cp, g in cmap.items() if cp in MD_PUA}
    if not bmp:
        raise SystemExit(f"no BMP PUA glyphs in {src}")

    opts = subset.Options()
    opts.layout_features = []
    opts.name_IDs = ["*"]
    opts.name_languages = ["*"]
    opts.notdef_outline = True
    opts.glyph_names = True
    opts.hinting = False
    sub = subset.Subsetter(opts)
    sub.populate(glyphs=sorted(set(bmp.values()) | set(md.values())))
    sub.subset(font)

    mapping = {cp + MONO_OFFSET: g for cp, g in bmp.items()}
    mapping.update({plane16(cp): g for cp, g in {**bmp, **md}.items()})
    colored = add_color_glyphs(font, cmap, mapping)

    # (3,1) は Windows がフォントを Unicode 用と認めるのに要る。中身は空で、写した先は (3,10) / (0,4) に置く
    tables = []
    for pid, eid, fmt, m in ((3, 1, 4, {}), (0, 4, 12, mapping), (3, 10, 12, mapping)):
        t = CmapSubtable.newSubtable(fmt)
        t.platformID, t.platEncID, t.language = pid, eid, 0
        t.cmap = dict(m)
        tables.append(t)
    cm = newTable("cmap")
    cm.tableVersion = 0
    cm.tables = tables
    font["cmap"] = cm

    # 元の名前が残ると、主フォント (元の family) としてこのファイルが選ばれうる
    name = font["name"]
    name.names = [n for n in name.names if n.nameID not in (1, 2, 3, 4, 6, 16, 17, 21, 22)]
    for nid, val in ((1, FAMILY), (2, "Regular"), (3, f"{PS_NAME};generated"),
                     (4, f"{FAMILY} Regular"), (6, PS_NAME)):
        name.setName(val, nid, 3, 1, 0x409)
        name.setName(val, nid, 1, 0, 0)

    os2 = font["OS/2"]
    os2.usFirstCharIndex = 0xFFFF
    os2.usLastCharIndex = 0xFFFF
    os2.setUnicodeRanges({57, 90})  # 57: plane 0 以外, 90: 私用領域

    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(".tmp")
    font.save(tmp)
    try:
        os.replace(tmp, out)
    except OSError as e:
        tmp.unlink(missing_ok=True)
        raise SystemExit(f"cannot replace {out} (in use by a running terminal?): {e}")
    return len(bmp) + len(md), colored


def main() -> None:
    src = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_SOURCE
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else DEFAULT_OUT
    if not src.is_file():
        raise SystemExit(f"source font not found: {src}")
    # 元とこのスクリプトが変わっていなければ作り直さない
    newest_input = max(src.stat().st_mtime, Path(__file__).stat().st_mtime)
    if out.is_file() and out.stat().st_mtime >= newest_input:
        print(f"{out}: up to date")
        return
    n, colored = build(src, out)
    print(f"{out}: {n} icons from {src.name}, {colored} colored")


if __name__ == "__main__":
    main()
