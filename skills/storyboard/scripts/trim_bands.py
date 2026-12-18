"""Collapses the plain bands of a photo (runs of rows in one colour, taller
than --min px) to --keep px each, so a screenshot's empty middle does not
make a frame tall. Writes a new file unless --out is the input itself.

usage: python -E -P -B trim_bands.py <in image> --out <out image> [--min 80] [--keep 32]
       [--margin 20] [--dry-run]

Prints each band (top, bottom) in image pixels and the size before and after.
Bands are found as in ui-visual-check's bands.py: a row is plain when its grey
levels vary by less than 6 between the side margins. A band touching the top
or the bottom of the image is collapsed too (keep/2 px stay). Red frames of
an img view are given in the photo's CSS px, so set them after trimming.
Needs Pillow; the output format follows the extension (.webp at quality 92)."""
import argparse
from pathlib import Path

from PIL import Image


def bands(im: Image.Image, min_h: int, margin: int) -> list[tuple[int, int]]:
    g = im.convert("L")
    w, h = g.size
    px = g.load()

    def plain(y: int) -> bool:
        vals = [px[x, y] for x in range(margin, max(margin + 1, w - margin), 2)]
        return max(vals) - min(vals) < 6

    out, start = [], None
    for y in range(h):
        if plain(y):
            start = y if start is None else start
        else:
            if start is not None and y - start > min_h:
                out.append((start, y))
            start = None
    if start is not None and h - start > min_h:
        out.append((start, h))
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("--out", required=True)
    ap.add_argument("--min", type=int, default=80, help="collapse bands taller than this (image px)")
    ap.add_argument("--keep", type=int, default=32, help="height left of each band (image px)")
    ap.add_argument("--margin", type=int, default=20, help="side margin left out (image px)")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    im = Image.open(a.src)
    w, h = im.size
    found = bands(im, a.min, a.margin)
    print("bands", found)
    if a.dry_run:
        return
    pieces, y = [], 0
    for top, bottom in found:
        pieces.append((y, min(h, top + a.keep // 2)))
        y = max(top + a.keep // 2, bottom - a.keep // 2)
    pieces.append((y, h))
    out_h = sum(b - t for t, b in pieces)
    out = Image.new(im.mode, (w, out_h))
    at = 0
    for t, b in pieces:
        out.paste(im.crop((0, t, w, b)), (0, at))
        at += b - t
    dst = Path(a.out)
    if dst.suffix.lower() == ".webp":
        out.save(dst, "WEBP", quality=92, method=6)
    else:
        out.save(dst)
    print("size", (w, h), "->", out.size)


if __name__ == "__main__":
    main()
