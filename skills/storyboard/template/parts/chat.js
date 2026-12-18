// Part "chat": a dark chat app window (kind "chat") and the input form a bot
// opens in it (kind "chat-form"). Drawn, not a screenshot; no logo or brand
// glyph. Needs parts/chat.css. Load after the engine and before the data.
//
// kind "chat":
//   server  the name above the channel list
//   list    [{ cat, ch: ["name" | { n, on, voice, chg, gone }] }]; leave out for the chat alone
//   listOnly  true: the channel list alone
//   channel the open channel; msgs: the messages (see msg below)
//   input   "open" (default) | "locked" | "none"
// a message:
//   from (an author given to Chat.user), time, text: [paragraphs], hl (mentions
//   the viewer), sub (the small line under the text), card: { title, fields:
//   [[name, value]], foot, color }, buttons: [[label, "primary" | "secondary" |
//   "link", "off"]], edited, eph (a line only the presser sees), reply: { from,
//   text } (the line above a reply), chg (red frame round the message), chgSub
//   (red frame round the small line and the buttons only)
// kind "chat-form": from, title, warn, fields: [[label, value]], cancel, send
(() => {
  const SVG = {
    chevron: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>',
    speaker: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M11 5 6 9H2v6h4l5 4V5z"/><path d="M15.5 8.5a5 5 0 0 1 0 7M19 5a10 10 0 0 1 0 14"/></svg>',
    out: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="M15 3h6v6M10 14 21 3M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/></svg>',
    eye: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/></svg>',
    x: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M6 6l12 12M18 6 6 18"/></svg>',
    warn: '<svg viewBox="0 0 24 24"><path d="M12 2.5 23 21.5H1Z" fill="#f0b232"/><path d="M12 9v5.5" stroke="#1e1f22" stroke-width="2.4" stroke-linecap="round"/><circle cx="12" cy="18" r="1.4" fill="#1e1f22"/></svg>',
    plus: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M12 5v14M5 12h14"/></svg>',
  }
  // The app's own words; change them to the app being drawn.
  const text = {
    appTag: "アプリ",
    onlyYou: "これはあなただけに表示されています",
    deleteIt: "このメッセージを削除する",
    locked: "このチャンネルでメッセージを送信する権限がありません。",
    inputTo: (channel) => `#${channel}へメッセージを送信`,
    edited: "(編集済)",
    cancel: "キャンセル",
    send: "送信",
  }
  const users = {}
  const user = (name, o) => { users[name] = o }
  const who = (name) => users[name] || { color: "#5c5e66", letter: String(name || "?").slice(0, 1) }

  const button = ([label, style = "secondary", flag]) => `<span class="cx-btn ${style}${flag === "off" ? " off" : ""}">${label}${style === "link" ? SVG.out : ""}</span>`
  const channelRow = (c) => {
    const x = typeof c === "string" ? { n: c } : c
    if (x.gone) return '<div class="cx-ch gone chg"></div>'
    const cls = ["cx-ch", x.on && "on", x.chg && "chg"].filter(Boolean).join(" ")
    return `<div class="${cls}"><span class="ic">${x.voice ? SVG.speaker : "#"}</span><span class="nm">${x.n}</span></div>`
  }
  const side = (v) => `<div class="cx-side"><div class="cx-server">${v.server || ""}${SVG.chevron}</div><div class="cx-chlist">${
    v.list.map((g) => `${g.cat ? `<div class="cx-cat">${g.cat}${SVG.chevron}</div>` : ""}${g.ch.map(channelRow).join("")}`).join("")}</div></div>`
  const reply = (r) => {
    const u = who(r.from)
    return `<div class="cx-reply"><span class="mini" style="background:${u.color}">${u.letter}</span>${u.bot ? `<span class="cx-tag">${text.appTag}</span>` : ""}<span class="rn">${r.from}</span><span class="rt">${r.text}</span></div>`
  }
  const card = (c) => `<div class="cx-card"${c.color ? ` style="border-left-color:${c.color}"` : ""}>${c.title ? `<div class="ct">${c.title}</div>` : ""}${
    (c.fields || []).map(([k, val]) => `<div class="cf"><div class="k">${k}</div><div>${val}</div></div>`).join("")}${c.foot ? `<div class="foot">${c.foot}</div>` : ""}</div>`
  const msg = (m) => {
    const u = who(m.from)
    const edited = m.edited ? `<span class="cx-edited">${text.edited}</span>` : ""
    const sub = m.sub ? `<p class="cx-sub">${m.sub}${edited}</p>` : ""
    const btns = m.buttons ? `<div class="cx-btns">${m.buttons.map(button).join("")}</div>` : ""
    const tail = m.chgSub ? `<div class="cx-zone chg">${sub}${btns}</div>` : sub + btns
    const eph = m.eph ? `<div class="cx-eph-foot">${SVG.eye}${text.onlyYou}・<span class="lnk">${text.deleteIt}</span></div>` : ""
    const cls = ["cx-m", m.hl && "hl", m.eph && "eph", m.chg && "chg"].filter(Boolean).join(" ")
    // (編集済) goes at the end of the last line of the text, or of the small line under it.
    const paras = m.text || []
    const body = paras.map((p, i) => `<p>${p}${!m.sub && i === paras.length - 1 ? edited : ""}</p>`).join("")
    return `<div class="${cls}">${m.reply ? reply(m.reply) : ""}<div class="cx-av" style="background:${u.color}">${u.letter}</div><div><div class="cx-who"><span class="nm">${m.from}</span>${
      u.bot ? `<span class="cx-tag">${text.appTag}</span>` : ""}<span class="t">${m.time || ""}</span></div><div class="cx-body">${body}${m.sub || paras.length ? "" : edited}${m.card ? card(m.card) : ""}${tail}${eph}</div></div></div>`
  }
  const input = (v) => {
    if (v.input === "none") return ""
    if (v.input === "locked") return `<div class="cx-input locked">${text.locked}</div>`
    return `<div class="cx-input">${SVG.plus}${text.inputTo(v.channel)}</div>`
  }
  const render = (v) => {
    const cls = v.listOnly ? " list-only" : v.list ? "" : " chat-only"
    const main = v.listOnly ? "" : `<div class="cx-main"><div class="cx-top"><span class="h">#</span>${v.channel}</div><div class="cx-msgs">${(v.msgs || []).map(msg).join("")}</div>${input(v)}</div>`
    return `<div class="cx${cls}">${v.list ? side(v) : ""}${main}</div>`
  }
  const renderForm = (v) => {
    const u = who(v.from)
    return `<div class="cx-form-wrap"><div class="cx-form"><div class="mh"><span class="ic" style="background:${u.color}">${u.letter}</span><span>${v.title}</span><span class="x">${SVG.x}</span></div>${
      v.warn ? `<div class="warn">${SVG.warn}<span>${v.warn}</span></div>` : ""}${
      (v.fields || []).map(([label, value]) => `<div><div class="ml">${label}</div><div class="ta">${value}</div></div>`).join("")}<div class="mf"><span class="cancel">${v.cancel || text.cancel}</span><span class="send">${v.send || text.send}</span></div></div></div>`
  }

  SB.kind("chat", {
    width: (v) => (v.listOnly ? 260 : v.list ? 640 : 560),
    zoom: true,
    stretch: (v) => !v.listOnly,
    render,
  })
  SB.kind("chat-form", { width: 512, zoom: true, render: renderForm })

  window.Chat = {
    user,
    text,
    mention: (name) => `<span class="cx-mention">@${name}</span>`,
    channel: (name) => `<span class="cx-mention">#${name}</span>`,
    quote: (s) => `<span class="cx-quote">${s}</span>`,
  }
})()
