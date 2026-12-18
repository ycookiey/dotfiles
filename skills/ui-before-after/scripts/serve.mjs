// Serves a comparison page on this machine only, and writes the items checked
// on it (config `choices: true`) to a JSON file, so whoever made the page can
// read the choice without a browser.
//
// usage: node serve.mjs --page <page.html> --choices <choices.json> [--port 8765]
//
// GET  /         the page
// GET  /choices  the saved choice (404 until something is checked)
// POST /choices  saves the choice: { updatedAt, checked: [id], items: [{ id, title, checked }] }
//
// It listens on 127.0.0.1 and answers only requests whose Host is this
// machine, so other machines and other sites in the browser cannot reach it.
import fs from "node:fs"
import http from "node:http"
import path from "node:path"
import { parseArgs } from "node:util"

const { values } = parseArgs({
  options: { page: { type: "string" }, choices: { type: "string" }, port: { type: "string", default: "8765" } },
})
if (!values.page || !values.choices) {
  console.error("usage: node serve.mjs --page <page.html> --choices <choices.json> [--port 8765]")
  process.exit(2)
}
const page = path.resolve(values.page)
const choices = path.resolve(values.choices)
const port = Number(values.port)
const hosts = new Set([`127.0.0.1:${port}`, `localhost:${port}`])
const MAX_BODY = 1 << 20

const valid = (d) =>
  d !== null &&
  typeof d === "object" &&
  Array.isArray(d.checked) &&
  d.checked.every((id) => typeof id === "string") &&
  Array.isArray(d.items)

const server = http.createServer((req, res) => {
  const send = (status, body = "", type = "text/plain; charset=utf-8") => {
    res.writeHead(status, { "Content-Type": type, "Cache-Control": "no-store" })
    res.end(body)
  }
  if (!hosts.has(req.headers.host ?? "")) return send(403, "forbidden host")
  const url = new URL(req.url ?? "/", `http://${req.headers.host}`)
  if (req.method === "GET" && url.pathname === "/") {
    return send(200, fs.readFileSync(page), "text/html; charset=utf-8")
  }
  if (url.pathname !== "/choices") return send(404, "not found")
  if (req.method === "GET") {
    if (!fs.existsSync(choices)) return send(404, "no choice yet")
    return send(200, fs.readFileSync(choices), "application/json; charset=utf-8")
  }
  if (req.method !== "POST") return send(405, "method not allowed")
  // Another site's page can post here without reading the answer; its Origin gives it away.
  const from = req.headers.origin
  if (from !== undefined && !hosts.has(from.replace(/^http:\/\//, ""))) return send(403, "forbidden origin")
  let size = 0
  const chunks = []
  req.on("data", (c) => {
    size += c.length
    if (size > MAX_BODY) req.destroy()
    else chunks.push(c)
  })
  req.on("end", () => {
    let data
    try {
      data = JSON.parse(Buffer.concat(chunks).toString("utf8"))
    } catch {
      return send(400, "not JSON")
    }
    if (!valid(data)) return send(400, "expected { checked: [id], items: [...] }")
    // Write next to the file and rename, so a reader never sees half a file.
    const tmp = `${choices}.tmp`
    fs.writeFileSync(tmp, JSON.stringify(data, null, 1) + "\n")
    fs.renameSync(tmp, choices)
    console.log(`${new Date().toISOString()} saved ${data.checked.length} checked: ${data.checked.join(", ")}`)
    send(204)
  })
})
server.listen(port, "127.0.0.1", () => console.log(`http://127.0.0.1:${port}/  (choices -> ${choices})`))
