"""Prints the plain bands (runs of rows in one colour, inside the side margins)
taller than a limit in screenshots: empty space that makes a picture tall.

usage: python -E -P -B bands.py <image or folder> [--min 40] [--margin 20]

For each image: its size and the bands as (top, bottom) in pixels. A band is a
run of rows whose grey levels vary by less than 6 between the side margins.
Needs Pillow."""
import argparse
from pathlib import Path

from PIL import Image


def bands(path: Path, min_h: int, margin: int) -> list[tuple[int, int]]:
    im = Image.open(path).convert("L")
    w, h = im.size
    px = im.load()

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
    ap.add_argument("target")
    ap.add_argument("--min", type=int, default=40, help="report bands taller than this (px)")
    ap.add_argument("--margin", type=int, default=20, help="side margin left out (px)")
    a = ap.parse_args()
    t = Path(a.target)
    files = sorted(p for p in t.iterdir() if p.suffix.lower() in {".png", ".jpg", ".jpeg", ".webp"}) if t.is_dir() else [t]
    for p in files:
        size = Image.open(p).size
        print(p.name, size, bands(p, a.min, a.margin))


if __name__ == "__main__":
    main()
