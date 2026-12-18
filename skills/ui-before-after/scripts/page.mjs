// The comparison page: items with their notes, and each shot's changed bands
// in one frame, with the changed regions boxed in red. The frame lays the
// before shot over the after one: by default the two blink in turn (a change
// catches the eye at once, with no sweep to wait for) until the frame is
// pressed; a divider can be dragged across, or one side shown whole. The red
// boxes can be hidden, so they do not cover what is being compared.

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;")
/** Escapes text and turns `code` spans into <code>. */
const md = (s) => esc(s).replace(/`([^`]+)`/g, "<code>$1</code>")

const DEFAULT_TEXT = {
  before: "変更前",
  after: "変更後",
  side: "表示",
  blink: "点滅",
  slider: "スライダー",
  width: "画像の幅",
  keys: "1 変更前・2 変更後・3 スライダー・4 点滅・5 赤い枠の表示。点滅は画像を押すか空白キーで止める。スライダーは画像を引くか ← →",
  boxes: "赤い枠",
  noDiff: "変更前と変更後で違いはない",
  onlyAfter: "この場面は変更後にしか起きない",
  onlyBefore: "この場面は変更前にしかない",
  full: "画面全体を開く",
  changes: (n) => `変わった所 ${n} か所`,
  summary: ["項目", "内容", "種類", "推奨"],
  now: "今",
  afterChange: "変更後",
  rec: "推奨",
  choose: "入れる",
  choiceSaved: "選んだ項目を保存した",
  choiceLoaded: "保存した選択を読み込んだ",
  choiceUnsent: "サーバーに届かない。選択はこのブラウザに残し、つながったら送る",
  choiceNotServed: "ファイルとして開いているので、選択はこのブラウザにだけ残る(serve.mjs で開くとファイルに保存する)",
}

const boxes = (list) =>
  list
    .map(
      (b) =>
        `<span class="box" style="left:${b.left.toFixed(3)}%;top:${b.top.toFixed(3)}%;width:${b.width.toFixed(3)}%;height:${b.height.toFixed(3)}%"></span>`
    )
    .join("")

// The after shot sizes the frame; the before shot and its boxes lie over it,
// clipped at the divider (--pos) in the slider, or shown whole or hidden.
const stage = ({ pair, caption, t, tall }) => `
      <div class="stage${tall ? " tall" : ""}" tabindex="0" aria-label="${esc(caption)}: ${esc(t.before)}と${esc(t.after)}">
        <div class="layer">
          <div class="part-after"><img alt="${esc(caption)}(${esc(t.after)})" src="${pair.after.src}">${boxes(pair.after.boxes)}</div>
          <div class="part-before"><img alt="${esc(caption)}(${esc(t.before)})" src="${pair.before.src}">${boxes(pair.before.boxes)}</div>
          <span class="divider" aria-hidden="true"></span>
        </div>
        <span class="tag tag-before">${esc(t.before)}</span><span class="tag tag-after">${esc(t.after)}</span>
      </div>`

const view = (v, caption, t) => {
  const cls = `view w-${esc(v.width)}`
  if (v.only !== undefined) {
    return `<div class="${cls}"><p class="note">${esc(v.only === "after" ? t.onlyAfter : t.onlyBefore)}</p>
      <div class="still"><img alt="${esc(caption)}" src="${v.full}"></div></div>`
  }
  const head =
    v.blocks.length === 0
      ? `<p class="note">${esc(t.noDiff)}</p>`
      : `<p class="count">${esc(t.changes(v.bands.length))}</p>`
  const bands = v.bands.map((pair) => stage({ pair, caption, t })).join("")
  return `<div class="${cls}">${head}${bands}
      <details${v.blocks.length === 0 ? " open" : ""}><summary>${esc(t.full)}</summary>${stage({
        pair: v.full,
        caption,
        t,
        tall: true,
      })}</details></div>`
}

/** JSON for inside a <script>: "<" escaped so a value cannot close the tag. */
const scriptJson = (v) => JSON.stringify(v).replace(/</g, "\\u003c")

// A checkbox for adopting an item; every box with the same data-choice stays in step.
const choiceBox = (g, t) =>
  `<input type="checkbox" class="choice" data-choice="${esc(g.id)}" aria-label="${esc(g.label)}: ${esc(t.choose)}">`

const section = (g, t, choices) => {
  const pairs = [
    g.now !== undefined ? `<div><dt>${esc(t.now)}</dt><dd>${md(g.now)}</dd></div>` : "",
    g.after !== undefined ? `<div><dt>${esc(t.afterChange)}</dt><dd>${md(g.after)}</dd></div>` : "",
  ].join("")
  return `
<section id="${esc(g.id)}">
  <header class="sec-head">
    <p class="eyebrow">${esc(g.label)}</p>
    <h2>${esc(g.title)}</h2>
    ${g.where !== undefined ? `<p class="where">${md(g.where)}</p>` : ""}
    ${choices ? `<label class="choose">${choiceBox(g, t)}${esc(t.choose)}</label>` : ""}
  </header>
  ${pairs !== "" ? `<dl class="ba">${pairs}</dl>` : ""}
  ${g.facts?.length ? `<ul class="facts">${g.facts.map((f) => `<li>${md(f)}</li>`).join("")}</ul>` : ""}
  ${g.rec !== undefined ? `<p class="rec"><span>${esc(t.rec)}</span>${md(g.rec)}</p>` : ""}
  ${g.shots
    .map(
      (s) => `<div class="shot"><h3>${esc(s.caption)}</h3>${s.note !== undefined ? `<p class="where">${md(s.note)}</p>` : ""}${s.views
        .map((v) => view(v, s.caption, t))
        .join("")}</div>`
    )
    .join("")}
</section>`
}

export const pageHtml = ({ config, groups, widths, widthConfig }) => {
  const t = { ...DEFAULT_TEXT, ...(config.text ?? {}) }
  const storageKey = config.storageKey ?? "ui-before-after"
  const firstWidth = config.defaultWidth ?? widths[0] ?? ""
  // The summary's columns: the item and its title always; the current and the
  // changed wording, the kind and the recommendation when any item has them,
  // so a change that is only wording can be judged from the table alone.
  const [itemHead, titleHead, kindHead, recHead] = t.summary
  // config.choices: a checkbox per item to pick what to adopt (see serve.mjs).
  const choices = config.choices === true
  const columns = [
    ...(choices ? [{ head: t.choose, cell: (g) => choiceBox(g, t) }] : []),
    { head: itemHead, cell: (g) => `<a href="#${esc(g.id)}">${esc(g.label)}</a>` },
    { head: titleHead, cell: (g) => esc(g.title) },
    { head: t.now, show: (g) => g.now !== undefined, cell: (g) => (g.now !== undefined ? `<span class="was">${md(g.now)}</span>` : "") },
    { head: t.afterChange, show: (g) => g.after !== undefined, cell: (g) => (g.after !== undefined ? md(g.after) : "") },
    { head: kindHead, show: (g) => g.kind !== undefined, cell: (g) => (g.kind !== undefined ? `<span class="chip">${esc(g.kind)}</span>` : "") },
    { head: recHead, show: (g) => g.rec !== undefined, cell: (g) => (g.rec !== undefined ? md(String(g.rec).split("。")[0]) : "") },
  ].filter((c) => c.show === undefined || groups.some(c.show))
  const summary =
    config.summary === false
      ? ""
      : `<div class="tablewrap"><table><thead><tr>${columns.map((c) => `<th>${esc(c.head)}</th>`).join("")}</tr></thead><tbody>${groups
          .map((g) => `<tr>${columns.map((c) => `<td>${c.cell(g)}</td>`).join("")}</tr>`)
          .join("")}</tbody></table></div>`
  const widthButtons = widths
    .map((w) => `<button type="button" class="seg-btn" data-width="${esc(w)}" aria-pressed="false">${esc(widthConfig[w]?.label ?? w)}</button>`)
    .join("")
  const hideOtherWidths = widths
    .map((w) => `body[data-width="${w}"] .view:not(.w-${w}) { display: none; }`)
    .join("\n")
  const narrow = widths
    .filter((w) => widthConfig[w]?.frameMaxWidth !== undefined)
    .map((w) => `body[data-width="${w}"] .stage, body[data-width="${w}"] .still { max-width: ${Number(widthConfig[w].frameMaxWidth)}px; }`)
    .join("\n")
  return `<title>${esc(config.title ?? "変更前後の比較")}</title>
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=BIZ+UDPGothic:wght@400;700&family=IBM+Plex+Mono:wght@400;500&display=swap">
<style>
/* Layout: one reading column; each item lists its notes, then each shot's changed bands in one frame that flips between before and after. */
:root {
  --bg: #f6f7f9; --panel: #ffffff; --fg: #1b2230; --muted: #5a6475; --line: #dde1e8;
  --accent: #2553b5; --accent-soft: #e6ecf8; --before: #5b4a1e; --before-soft: #fff1cc; --box: #e0242b;
  --font-body: "BIZ UDPGothic", "Hiragino Sans", "Yu Gothic UI", system-ui, sans-serif;
  --font-mono: "IBM Plex Mono", ui-monospace, Consolas, monospace;
}
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) {
  --bg: #12161d; --panel: #1a2029; --fg: #e5e9f0; --muted: #9aa4b5; --line: #2c3442;
  --accent: #8fb0ff; --accent-soft: #1f2a40; --before: #f3d58a; --before-soft: #3a3016; --box: #ff5a5f; color-scheme: dark } }
:root[data-theme="dark"] {
  --bg: #12161d; --panel: #1a2029; --fg: #e5e9f0; --muted: #9aa4b5; --line: #2c3442;
  --accent: #8fb0ff; --accent-soft: #1f2a40; --before: #f3d58a; --before-soft: #3a3016; --box: #ff5a5f; color-scheme: dark }
body { background: var(--bg); color: var(--fg); font-family: var(--font-body); font-size: 15px; line-height: 1.75; }
.wrap { max-width: 1120px; margin: 0 auto; padding-inline: 16px; padding-block: 24px 64px; display: grid; gap: 40px; }
h1 { font-size: 1.6rem; line-height: 1.3; margin: 0; text-wrap: balance; }
h2 { font-size: 1.25rem; line-height: 1.4; margin: 0; text-wrap: balance; }
h3 { font-size: .95rem; margin: 0; }
p { margin: 0; }
code { font-family: var(--font-mono); font-size: .88em; background: var(--accent-soft); padding: 0 .3em; border-radius: 3px; }
a { color: var(--accent); }
a:focus-visible, button:focus-visible, .stage:focus-visible, summary:focus-visible { outline: 3px solid var(--accent); outline-offset: 2px; }
.intro { display: grid; gap: 12px; max-width: 70ch; }
.intro .muted, .note, .count, .hint { color: var(--muted); }
.toolbar { position: sticky; top: env(safe-area-inset-top, 0px); z-index: 3; background: var(--bg); padding-block: 8px; border-bottom: 1px solid var(--line); display: flex; flex-wrap: wrap; gap: 8px 16px; align-items: center; }
.toolbar .label { font-size: .85rem; color: var(--muted); letter-spacing: .04em; }
.hint { font-size: .8rem; flex-basis: 100%; }
.seg { display: inline-flex; border: 1px solid var(--line); border-radius: 6px; overflow: hidden; }
.seg-btn { border: 0; padding: 4px 14px; cursor: pointer; font: inherit; font-size: .9rem; background: var(--panel); color: var(--fg); }
.seg-btn[aria-pressed="true"] { background: var(--accent); color: var(--panel); font-weight: 700; }
.seg-btn[data-view="before"][aria-pressed="true"] { background: var(--before); color: var(--panel); }
.tablewrap { overflow-x: auto; }
table { border-collapse: collapse; width: 100%; font-size: .92rem; background: var(--panel); }
th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid var(--line); vertical-align: top; }
th { font-size: .8rem; letter-spacing: .04em; color: var(--muted); font-weight: 700; }
.was { color: var(--muted); text-decoration: line-through; text-decoration-color: var(--box); }
.chip { display: inline-block; font-size: .78rem; padding: 0 8px; border-radius: 999px; background: var(--accent-soft); color: var(--accent); white-space: nowrap; }
section { display: grid; gap: 16px; padding-top: 8px; border-top: 2px solid var(--line); scroll-margin-top: 72px; }
.sec-head { display: grid; gap: 4px; }
.eyebrow { font-family: var(--font-mono); font-size: .85rem; color: var(--accent); letter-spacing: .04em; }
.where { color: var(--muted); font-size: .9rem; }
.ba { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 12px; margin: 0; }
.ba div { background: var(--panel); border: 1px solid var(--line); border-radius: 6px; padding: 12px 14px; min-width: 0; }
.ba dt { font-size: .8rem; font-weight: 700; color: var(--muted); letter-spacing: .04em; }
.ba dd { margin: 4px 0 0; }
.facts { margin: 0; padding-left: 1.2em; display: grid; gap: 6px; max-width: 80ch; }
.rec { display: flex; gap: 10px; align-items: baseline; flex-wrap: wrap; }
.rec span { font-size: .8rem; font-weight: 700; color: var(--panel); background: var(--accent); padding: 0 8px; border-radius: 4px; }
.shot { display: grid; gap: 8px; min-width: 0; }
.view { display: grid; gap: 8px; min-width: 0; }
.count, .note { font-size: .85rem; }
.stage { position: relative; border: 2px solid var(--accent); border-radius: 6px; background: var(--panel); overflow: hidden; touch-action: pan-y; user-select: none; }
body[data-shown="before"] .stage { border-color: var(--before); }
body[data-view="slide"] .stage { border-color: var(--line); cursor: ew-resize; }
body:not([data-view="slide"]) .stage { cursor: pointer; }
.stage.tall { max-height: 80vh; overflow: auto; }
.layer { position: relative; }
.layer img, .still img { display: block; width: 100%; height: auto; -webkit-user-drag: none; }
.part-after { position: relative; }
.part-before { position: absolute; top: 0; left: 0; right: 0; background: var(--panel); }
body[data-view="slide"] .part-before { clip-path: inset(0 calc(100% - var(--pos, 50%)) 0 0); }
body[data-shown="after"] .part-before { display: none; }
body[data-shown="before"] .part-after { visibility: hidden; }
.divider { position: absolute; top: 0; bottom: 0; left: var(--pos, 50%); width: 2px; margin-left: -1px; background: var(--fg); box-shadow: 0 0 0 1px rgba(255,255,255,.8); pointer-events: none; }
.divider::after { content: ""; position: absolute; top: 50%; left: 50%; width: 14px; height: 28px; margin: -14px 0 0 -7px; border-radius: 7px; background: var(--fg); box-shadow: 0 0 0 2px rgba(255,255,255,.8); }
body:not([data-view="slide"]) .divider { display: none; }
.still { border: 1px solid var(--line); border-radius: 6px; overflow: auto; max-height: 80vh; }
.choose { display: inline-flex; gap: 6px; align-items: center; font-size: .9rem; font-weight: 700; cursor: pointer; }
.choice { width: 18px; height: 18px; accent-color: var(--accent); cursor: pointer; }
.save-state { font-size: .8rem; color: var(--muted); }
.box { position: absolute; border: 2px solid var(--box); border-radius: 2px; box-shadow: 0 0 0 1px rgba(255,255,255,.7); pointer-events: none; }
body[data-boxes="off"] .box { display: none; }
.tag { position: absolute; top: 6px; font-size: .78rem; font-weight: 700; padding: 1px 8px; border-radius: 4px; pointer-events: none; }
.tag-before { left: 6px; background: var(--before); color: var(--panel); }
.tag-after { right: 6px; background: var(--accent); color: var(--panel); }
body[data-shown="after"] .tag-before, body[data-shown="before"] .tag-after { display: none; }
body[data-shown="after"] .tag-after { right: auto; left: 6px; }
${widths.length > 0 ? `body:not([data-width]) .view:not(.w-${firstWidth}) { display: none; }` : ""}
details summary { cursor: pointer; font-size: .85rem; color: var(--accent); }
details[open] summary { margin-bottom: 8px; }
${hideOtherWidths}
${narrow}
</style>
<div class="wrap">
  <header class="intro">
    <h1>${esc(config.heading ?? config.title ?? "変更前後の比較")}</h1>
    ${(config.intro ?? []).map((p, i) => `<p${i > 0 ? ' class="muted"' : ""}>${md(p)}</p>`).join("\n    ")}
  </header>
  ${summary}
  <div class="toolbar" role="group" aria-label="${esc(t.side)}">
    <span class="label">${esc(t.side)}</span>
    <span class="seg"><button type="button" class="seg-btn" data-view="blink" aria-pressed="true">${esc(t.blink)}</button><button type="button" class="seg-btn" data-view="before" aria-pressed="false">${esc(t.before)}</button><button type="button" class="seg-btn" data-view="after" aria-pressed="false">${esc(t.after)}</button><button type="button" class="seg-btn" data-view="slide" aria-pressed="false">${esc(t.slider)}</button></span>
    <span class="seg"><button type="button" class="seg-btn" data-boxes-toggle aria-pressed="true">${esc(t.boxes)}</button></span>
    ${choices ? `<span class="save-state" aria-live="polite"></span>` : ""}
    ${widths.length > 1 ? `<span class="label">${esc(t.width)}</span><span class="seg">${widthButtons}</span>` : ""}
    <span class="hint">${esc(t.keys)}</span>
  </div>
  ${groups.map((g) => section(g, t, choices)).join("\n")}
</div>
<script>
(function () {
  var key = ${JSON.stringify(storageKey)};
  var body = document.body;
  function press(attr, value) {
    document.querySelectorAll(".seg-btn[data-" + attr + "]").forEach(function (b) {
      b.setAttribute("aria-pressed", String(b.getAttribute("data-" + attr) === value));
    });
  }
  // data-view: the chosen way (blink / before / after / slide).
  // data-shown: which shot covers the frame (before / after; none in the slider).
  function show(side) { if (side) body.setAttribute("data-shown", side); else body.removeAttribute("data-shown"); }
  function setWidth(width) {
    body.setAttribute("data-width", width); press("width", width);
    try { localStorage.setItem(key + ":width", width) } catch (e) {}
  }
  var saved = null; try { saved = localStorage.getItem(key + ":width") } catch (e) {}
  var widths = ${JSON.stringify(widths)};
  setWidth(widths.indexOf(saved) >= 0 ? saved : ${JSON.stringify(firstWidth)});

  // Blinking: before and after in turn, every BLINK_MS, until paused.
  var BLINK_MS = 700, blinkTimer = null;
  function stopBlink() { if (blinkTimer !== null) { clearInterval(blinkTimer); blinkTimer = null } }
  function startBlink() {
    stopBlink();
    show("before");
    blinkTimer = setInterval(function () { show(body.getAttribute("data-shown") === "before" ? "after" : "before") }, BLINK_MS);
  }
  function setView(view) {
    body.setAttribute("data-view", view); press("view", view); stopBlink();
    if (view === "blink") startBlink();
    else show(view === "slide" ? null : view);
  }
  // The red boxes: shown by default; hiding them is remembered like the width.
  var boxesBtn = document.querySelector("[data-boxes-toggle]");
  function setBoxes(on) {
    body.setAttribute("data-boxes", on ? "on" : "off"); boxesBtn.setAttribute("aria-pressed", String(on));
    try { localStorage.setItem(key + ":boxes", on ? "on" : "off") } catch (e) {}
  }
  var savedBoxes = null; try { savedBoxes = localStorage.getItem(key + ":boxes") } catch (e) {}
  setBoxes(savedBoxes !== "off");
  boxesBtn.addEventListener("click", function () { setBoxes(body.getAttribute("data-boxes") === "off") });

  // The checkboxes for what to adopt. The choice is kept in this browser and,
  // when the page is served by serve.mjs, sent to it to be written to a file.
  // A choice the server has not received yet is sent again on the next load.
  var choiceBoxes = document.querySelectorAll("[data-choice]");
  if (choiceBoxes.length) {
    var items = ${scriptJson(choices ? groups.map((g) => ({ id: g.id, title: g.title })) : [])};
    var T = ${scriptJson({ saved: t.choiceSaved, loaded: t.choiceLoaded, unsent: t.choiceUnsent, notServed: t.choiceNotServed })};
    var ckey = key + ":choices", picked = {}, stateEl = document.querySelector(".save-state");
    var served = location.protocol === "http:" || location.protocol === "https:";
    function render() { choiceBoxes.forEach(function (b) { b.checked = !!picked[b.getAttribute("data-choice")] }) }
    function keep(pending) { try { localStorage.setItem(ckey, JSON.stringify({ picked: picked, pending: pending })) } catch (e) {} }
    function send() {
      if (!served) { stateEl.textContent = T.notServed; return }
      var body = {
        updatedAt: new Date().toISOString(),
        checked: items.filter(function (i) { return picked[i.id] }).map(function (i) { return i.id }),
        items: items.map(function (i) { return { id: i.id, title: i.title, checked: !!picked[i.id] } }),
      };
      fetch("choices", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })
        .then(function (r) { if (!r.ok) throw new Error(r.status); keep(false); stateEl.textContent = T.saved })
        .catch(function () { keep(true); stateEl.textContent = T.unsent });
    }
    choiceBoxes.forEach(function (b) {
      b.addEventListener("change", function () { picked[b.getAttribute("data-choice")] = b.checked; render(); keep(true); send() });
    });
    var local = null; try { local = JSON.parse(localStorage.getItem(ckey)) } catch (e) {}
    if (local && local.picked) picked = local.picked;
    render();
    if (!served) stateEl.textContent = T.notServed;
    else if (local && local.pending) send();
    else fetch("choices").then(function (r) { return r.ok ? r.json() : null }).then(function (d) {
      if (!d || !Array.isArray(d.checked)) return;
      picked = {}; d.checked.forEach(function (id) { picked[id] = true }); render(); keep(false); stateEl.textContent = T.loaded;
    }).catch(function () { stateEl.textContent = T.unsent });
  }

  var reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  setView(reduce ? "after" : "blink");

  // The slider's divider, shared by every frame: a percentage of the frame's width.
  var pos = 50;
  function setPos(p) { pos = Math.max(0, Math.min(100, p)); body.style.setProperty("--pos", pos + "%"); }
  setPos(50);

  // Pressing a frame pauses or resumes the blinking, flips the side shown, or
  // moves the divider.
  function pressFrame() {
    var view = body.getAttribute("data-view");
    if (view === "blink") { if (blinkTimer !== null) stopBlink(); else startBlink(); return }
    setView(view === "after" ? "before" : "after");
  }
  document.querySelectorAll(".seg-btn[data-view]").forEach(function (b) { b.addEventListener("click", function () { setView(b.getAttribute("data-view")) }) });
  document.querySelectorAll(".seg-btn[data-width]").forEach(function (b) { b.addEventListener("click", function () { setWidth(b.getAttribute("data-width")) }) });
  document.querySelectorAll(".stage").forEach(function (s) {
    var dragging = false;
    function toPointer(e) { var r = s.getBoundingClientRect(); setPos(((e.clientX - r.left) / r.width) * 100); }
    s.addEventListener("pointerdown", function (e) {
      if (body.getAttribute("data-view") !== "slide") { pressFrame(); return }
      dragging = true; s.setPointerCapture(e.pointerId); toPointer(e);
    });
    s.addEventListener("pointermove", function (e) { if (dragging) toPointer(e) });
    s.addEventListener("pointerup", function () { dragging = false });
    s.addEventListener("pointercancel", function () { dragging = false });
    s.addEventListener("keydown", function (e) {
      if (e.key === "Enter" && body.getAttribute("data-view") !== "slide") { e.preventDefault(); pressFrame() }
    });
  });
  document.addEventListener("keydown", function (e) {
    if (e.target && /^(INPUT|TEXTAREA|SELECT|BUTTON)$/.test(e.target.tagName)) return;
    var views = { "1": "before", "2": "after", "3": "slide", "4": "blink" };
    if (views[e.key]) { setView(views[e.key]); e.preventDefault() }
    else if (e.key === "5") { setBoxes(body.getAttribute("data-boxes") === "off"); e.preventDefault() }
    else if (body.getAttribute("data-view") === "slide" && (e.key === "ArrowLeft" || e.key === "ArrowRight")) {
      setPos(pos + (e.key === "ArrowLeft" ? -5 : 5)); e.preventDefault();
    } else if (e.key === " " && body.getAttribute("data-view") !== "slide") { pressFrame(); e.preventDefault() }
  });
})();
</script>
`
}
