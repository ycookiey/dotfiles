"""Shoots a storyboard made from the template at each width, every scene, every
scene tab and every frame tab, and checks it.

usage: python -E -P -B shoot.py <url> <out dir> [--widths 1400,390] [--expect-all]

For each width it prints (ASCII only; the shots go to <out dir>):
- errors: uncaught errors and console errors of the page
- overflow: whether the page is wider than the window, and the views whose
  content is wider than their box
- counts: scenes, frames, scene tabs, frame tabs, red frames (.chg and the
  frames on photos), lanes, missing images
- fork: per scene with lanes and per scene tab, side by side (wide) or
  stacked. Wide: the drawn fork has its lines and one arrow per lane, and each
  arrow's tip is within 2px of the middle of the lane's first person tag.
  Stacked: the fork is not drawn and its line of text is shown.
Shots: <width>-<NN>-<scene id>[-t<scene tab>][-f<frame tab group>a<option>].png,
and <width>-top.png (the first screen as the reader opens it).
--expect-all: also fail when a count is 0 (for the template's example, which
uses every feature once).
Exit code 1 when anything fails. Needs Playwright for Python.
The class names read here are listed in references/data.md."""
import argparse
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright

COUNTS = r"""
() => ({
  scenes: document.querySelectorAll('.scene').length,
  frames: document.querySelectorAll('.frame').length,
  sceneTabs: document.querySelectorAll('.stabs button').length,
  frameTabs: document.querySelectorAll('.ftabs button').length,
  redFrames: document.querySelectorAll('.chg').length + document.querySelectorAll('.shot .fr').length,
  lanes: document.querySelectorAll('.lane').length,
  brokenImages: [...document.images].filter(i => i.complete && i.naturalWidth === 0).map(i => i.getAttribute('src')),
})
"""
OVERFLOW = r"""
() => ({
  page: document.documentElement.scrollWidth > document.documentElement.clientWidth,
  views: [...document.querySelectorAll('.view')].filter(v => v.offsetParent && v.scrollWidth > v.clientWidth + 1)
    .map(v => (v.closest('.scene')?.id || '?') + ':' + (v.querySelector('.when')?.textContent || '').slice(0, 20)),
})
"""
FORK = r"""
(sc) => {
  const split = sc.querySelector('.split')
  if (!split || split.hidden) return null
  const svg = split.querySelector('.fork svg')
  const fork = split.querySelector('.fork').getBoundingClientRect()
  const lanes = [...split.querySelectorAll('.lane')].filter(l => !l.hidden)
  const text = split.querySelector('.fork-text')
  if (!split.classList.contains('wide')) {
    return { wide: false, lanes: lanes.length, drawn: svg.childElementCount, textShown: text.offsetParent !== null }
  }
  const tips = [...svg.querySelectorAll('path.tip')].map(p => { const b = p.getBBox(); return b.x + b.width / 2 })
  const scale = fork.width / (svg.viewBox.baseVal.width || fork.width)
  const tags = lanes.map(l => [...l.querySelectorAll('.frame .viewcap .person')].find(e => !e.closest('[hidden]')))
    .map(t => { const r = t.getBoundingClientRect(); return r.left + r.width / 2 - fork.left })
  const diffs = tags.map((x, i) => tips[i] === undefined ? null : Math.abs(tips[i] * scale - x))
  return { wide: true, lanes: lanes.length, lines: svg.querySelectorAll('path:not(.tip)').length, tips: tips.length, diffs: diffs.map(d => d === null ? null : Math.round(d * 10) / 10), textShown: text.offsetParent !== null }
}
"""


def shot(pg, sc, path: Path, pad: int = 8) -> None:
    """The scene with a margin, so red frames drawn just outside a picture are kept."""
    sc.scroll_into_view_if_needed()
    r = sc.evaluate("e => { const b = e.getBoundingClientRect(); return { x: b.left + scrollX, y: b.top + scrollY, w: b.width, h: b.height } }")
    width = pg.evaluate("document.documentElement.scrollWidth")
    x = max(0, r["x"] - pad)
    pg.screenshot(path=str(path), full_page=True, clip={"x": x, "y": max(0, r["y"] - pad), "width": min(width, r["x"] + r["w"] + pad) - x, "height": r["h"] + 2 * pad})


def settle(pg) -> None:
    """Waits two frames: the fork is redrawn in the frame after a width change,
    and a full-page shot changes the width (the scrollbar goes and comes back)."""
    pg.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))")


def check_fork(f: dict) -> bool:
    if f["wide"]:
        return f["lines"] >= 1 and f["tips"] == f["lanes"] and all(d is not None and d <= 2 for d in f["diffs"]) and not f["textShown"]
    return f["drawn"] == 0 and f["textShown"]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("url")
    ap.add_argument("out")
    ap.add_argument("--widths", default="1400,390")
    ap.add_argument("--expect-all", action="store_true")
    a = ap.parse_args()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    failed = False
    with sync_playwright() as p:
        b = p.chromium.launch(ignore_default_args=["--hide-scrollbars"])
        for w in [int(x) for x in a.widths.split(",")]:
            pg = b.new_page(viewport={"width": w, "height": 900})
            errs: list[str] = []
            pg.on("pageerror", lambda e: errs.append("pageerror: " + str(e)))
            pg.on("console", lambda m: errs.append("console: " + m.text) if m.type == "error" else None)
            pg.goto(a.url, wait_until="load")
            pg.wait_for_timeout(800)
            pg.screenshot(path=str(out / f"{w}-top.png"))
            counts = pg.evaluate(COUNTS)
            # Measured after every tab and option, since one may hold the widest picture.
            over_page = False
            over_views: list[str] = []

            def measure(tag: str) -> None:
                nonlocal over_page
                o = pg.evaluate(OVERFLOW)
                if o["page"]:
                    over_page = True
                    over_views.append(f"page wider than the window at {tag}")
                over_views.extend(f"{v} at {tag}" for v in o["views"] if f"{v} at {tag}" not in over_views)

            measure("load")
            forks: list[str] = []
            shots = 0
            for n, sc in enumerate(pg.locator(".scene").all(), 1):
                sid = sc.get_attribute("id")
                stabs = sc.locator(".stabs button")
                for k in range(max(1, stabs.count())):
                    if stabs.count():
                        stabs.nth(k).click()
                        pg.wait_for_timeout(150)
                    tag = f"-t{k}" if stabs.count() else ""
                    measure(f"{sid}{tag}")
                    settle(pg)
                    f = sc.evaluate(FORK)
                    if f is not None:
                        ok = check_fork(f)
                        failed |= not ok
                        forks.append(f"{sid}{tag} {'ok' if ok else 'FAIL'} {f}")
                    shot(pg, sc, out / f"{w}-{n:02d}-{sid}{tag}.png")
                    shots += 1
                    bars = [bar for bar in sc.locator(".ftabs").all() if bar.is_visible()]
                    for g, bar in enumerate(bars):
                        opts = bar.locator("button")
                        for j in range(1, opts.count()):
                            opts.nth(j).click()
                            pg.wait_for_timeout(150)
                            measure(f"{sid}{tag}-f{g}a{j}")
                            settle(pg)
                            f2 = sc.evaluate(FORK)
                            if f2 is not None and not check_fork(f2):
                                failed = True
                                forks.append(f"{sid}{tag}-f{g}a{j} FAIL {f2}")
                            shot(pg, sc, out / f"{w}-{n:02d}-{sid}{tag}-f{g}a{j}.png")
                            shots += 1
                        opts.nth(0).click()
            print(f"== width {w}")
            print("errors", len(errs))
            for e in errs:
                print("  ", e.encode("ascii", "backslashreplace").decode())
            print("overflow page", over_page, "views", len([v for v in over_views if not v.startswith("page ")]))
            for v in over_views:
                print("  ", v.encode("ascii", "backslashreplace").decode())
            print("counts", {k: v for k, v in counts.items() if k != "brokenImages"}, "broken images", counts["brokenImages"])
            for line in forks:
                print("fork", line.encode("ascii", "backslashreplace").decode())
            print("shots", shots + 1)
            failed |= bool(errs) or over_page or bool(over_views) or bool(counts["brokenImages"])
            failed |= counts["scenes"] == 0 or counts["frames"] == 0
            if a.expect_all:
                zero = [k for k, v in counts.items() if k != "brokenImages" and v == 0]
                if zero:
                    print("zero counts", zero)
                    failed = True
            pg.close()
        b.close()
    print("FAILED" if failed else "OK")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
