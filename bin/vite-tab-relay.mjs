// vite-tab-relay: a Vite plugin, dev server only, so a helper can send a tab that already shows a
// page to a new address instead of opening another tab (bin/dev-open).
//
// Each page this dev server serves tells it, over Vite's own HMR socket, which address it shows
// and whether it is the tab in front; the dev server keeps the list while the tab's socket is open.
//   GET  /__tab-relay/tabs              -> [{ href, visible }]
//   POST /__tab-relay/go?url=<address>  -> sends every open tab of the same path to <address>
//                                          (a full load); answers { sent }
//
// Use in a project's vite.config.ts, loaded only where an environment variable names this file,
// so the project itself does not depend on it (CI and other machines run without it):
//   const relay = process.env.VITE_TAB_RELAY
//     ? (await import(pathToFileURL(process.env.VITE_TAB_RELAY).href)).default()
//     : null
//   plugins: [relay, ...the others]   // before plugins that answer requests themselves
//
// A tab the browser has put to sleep has closed its socket and counts as closed.

const CLIENT = "virtual:tab-relay-client"
const RESOLVED = `\0${CLIENT}`
const PREFIX = "/__tab-relay"

// The page's side: say where it is now, again when that changes, and go where it is sent.
const CLIENT_CODE = `
if (import.meta.hot) {
  const hot = import.meta.hot
  const say = () => hot.send("tab-relay:here", { href: location.href, visible: document.visibilityState === "visible" })
  say()
  document.addEventListener("visibilitychange", say)
  addEventListener("popstate", say)
  for (const name of ["pushState", "replaceState"]) {
    const original = history[name]
    history[name] = function (...args) {
      const result = original.apply(this, args)
      say()
      return result
    }
  }
  hot.on("vite:ws:connect", say)
  hot.on("tab-relay:go", ({ url }) => {
    location.href = url
  })
}
`

const json = (res, status, body) => {
  res.statusCode = status
  res.setHeader("content-type", "application/json; charset=utf-8")
  res.setHeader("cache-control", "no-store")
  res.end(JSON.stringify(body))
}

export default function tabRelay() {
  /** @type {Map<object, { href: string, visible: boolean }>} keyed by the tab's HMR socket */
  const tabs = new Map()
  return {
    name: "tab-relay",
    apply: "serve",
    resolveId(id) {
      return id === CLIENT ? RESOLVED : undefined
    },
    load(id) {
      return id === RESOLVED ? CLIENT_CODE : undefined
    },
    transformIndexHtml() {
      return [{ tag: "script", attrs: { type: "module", src: `/@id/${CLIENT}` }, injectTo: "head" }]
    },
    configureServer(server) {
      server.ws.on("tab-relay:here", (data, client) => {
        if (typeof data?.href === "string") tabs.set(client, { href: data.href, visible: data.visible === true })
      })
      // Only the tabs whose socket is still open.
      const open = () => {
        const sockets = server.ws.clients
        for (const client of tabs.keys()) if (!sockets.has(client)) tabs.delete(client)
        return [...tabs]
      }
      server.middlewares.use(PREFIX, (req, res) => {
        // A page of another site can send requests here too; a browser names the site in Origin.
        // dev-open sends none.
        const from = req.headers.origin
        if (from !== undefined && from.replace(/^https?:\/\//, "") !== req.headers.host) {
          json(res, 403, { error: "only this server's pages and local programs" })
          return
        }
        const url = new URL(req.url ?? "/", "http://dev.invalid")
        if (req.method === "GET" && url.pathname === "/tabs") {
          json(res, 200, open().map(([, tab]) => tab))
          return
        }
        if (req.method === "POST" && url.pathname === "/go") {
          const target = url.searchParams.get("url")
          let path
          try {
            path = new URL(target ?? "").pathname
          } catch {
            json(res, 400, { error: "url must be a whole address" })
            return
          }
          const same = open().filter(([, tab]) => new URL(tab.href).pathname === path)
          for (const [client] of same) client.send("tab-relay:go", { url: target })
          json(res, 200, { sent: same.length, visible: same.some(([, tab]) => tab.visible) })
          return
        }
        json(res, 404, { error: "GET /tabs or POST /go?url=" })
      })
    },
  }
}
