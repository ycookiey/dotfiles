"""Writes every text a reader of a storyboard sees, scene by scene and tab by
tab, to a Markdown file for the reviewers of the wording (skill publish-review):
the page's title, lead and legend; each scene's title, line and 詳しく
(paragraphs and bullets); the words of a fork; each frame's caption and the
text in its picture (drawn screens and parts by their text, photos by their
alt), and each option of a frame's tabs.

usage: python -E -P -B extract_text.py <url> <out.md> [--shots <dir>] [--width 1400]

Lines are numbered (0001 ...) so a reviewer can point at them. With --shots,
every scene and scene tab is also shot at --width for the reviewer of the
reading. Prints only the output path and the number of lines.
Needs Playwright for Python. The class names read here are listed in
references/data.md."""
import argparse
from pathlib import Path

from playwright.sync_api import sync_playwright

# The text of one view: its caption, then what its picture shows.
JS_VIEW = r"""
(v) => {
  const cap = v.querySelector('.viewcap')?.innerText.replace(/\s+/g, ' ').trim() || ''
  const img = v.querySelector('.pic .shot img')
  const pic = v.querySelector('.pic')
  const text = img ? `[写真: ${img.alt}]` : (pic ? pic.innerText.replace(/\n{2,}/g, '\n').trim() : '')
  return { cap, text }
}
"""


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("url")
    ap.add_argument("out")
    ap.add_argument("--shots")
    ap.add_argument("--width", type=int, default=1400)
    a = ap.parse_args()
    shots = Path(a.shots) if a.shots else None
    if shots:
        shots.mkdir(parents=True, exist_ok=True)
    lines: list[str] = []

    def frame_lines(view) -> None:
        r = view.evaluate(JS_VIEW)
        lines.extend(["", f"## コマ: {r['cap']}", ""])
        lines.extend(f"    {t}" for t in r["text"].splitlines() if t.strip())

    with sync_playwright() as p:
        b = p.chromium.launch()
        pg = b.new_page(viewport={"width": a.width, "height": 900})
        pg.goto(a.url, wait_until="load")
        pg.wait_for_timeout(800)
        pg.evaluate("document.querySelectorAll('details').forEach(d => d.open = true)")
        lines += ["# ページの冒頭", "", "題: " + pg.locator("h1").inner_text(), ""]
        if pg.locator(".lead").inner_text().strip():
            lines += ["冒頭の文: " + pg.locator(".lead").inner_text(), ""]
        legend = pg.locator("#legend li").all_inner_texts()
        if legend:
            lines += ["## 絵の見方(凡例)", ""] + ["- " + t.replace("\n", " ") for t in legend]
        for sc in pg.locator(".scene").all():
            sid = sc.get_attribute("id")
            tabs = sc.locator(".stabs button")
            for k in range(max(1, tabs.count())):
                if tabs.count():
                    tabs.nth(k).click()
                    pg.wait_for_timeout(150)
                head = sc.locator(".scene-head").inner_text().replace("\n", " ")
                tabname = f"(タブ「{tabs.nth(k).inner_text()}」)" if tabs.count() else ""
                lines += ["", f"# 場面 {head} {tabname}".rstrip(), ""]
                for ln in sc.locator("p.line").all():
                    if ln.is_visible():
                        lines.append("1行の説明: " + ln.inner_text())
                for d in sc.locator("details.more > p, details.more li").all():
                    if d.is_visible():
                        bullet = d.evaluate("e => e.tagName") == "LI"
                        lines.append(("詳しく(箇条書き): " if bullet else "詳しく: ") + d.inner_text())
                split = sc.locator(".split")
                if split.count() and split.is_visible():
                    lines.append("分かれ目の文(狭い幅で表示): " + sc.locator(".fork-text").inner_text())
                    for lh in sc.locator(".lane:not([hidden]) .lane-head").all():
                        lines.append("列の頭の文(狭い幅で表示): " + lh.text_content())
                for f in sc.locator(".frame").all():
                    if not f.is_visible():
                        continue
                    bar = f.locator(".ftabs")
                    if bar.count():
                        opts = bar.locator("button")
                        for j in range(opts.count()):
                            opts.nth(j).click()
                            pg.wait_for_timeout(100)
                            lines.extend(["", f"(このコマのタブ「{opts.nth(j).inner_text()}」)"])
                            frame_lines(f.locator(".alt:not([hidden]) .view"))
                        opts.nth(0).click()
                    else:
                        frame_lines(f.locator(".view"))
                if shots:
                    sc.screenshot(path=str(shots / f"{sid}{'-t' + str(k) if tabs.count() else ''}.png"))
        b.close()
    numbered = [f"{i + 1:04d}  {line}" for i, line in enumerate(lines)]
    Path(a.out).write_bytes(("\n".join(numbered) + "\n").encode("utf-8"))
    print(a.out, len(lines), "lines")


if __name__ == "__main__":
    main()
