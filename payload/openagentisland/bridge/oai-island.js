// OpenAgentIsland bridge for OpenCode (v2).
//
// An opencode PLUGIN (not a hook script like the Claude side) because v2 runs
// one machine-wide service whose bus events only reliably reach external SSE
// subscribers sometimes; a plugin runs INSIDE the server and sees every event.
// It speaks the SAME unix-socket protocol as bridge/oai_hook.py, so the island
// treats opencode sessions exactly like Claude ones.
//
// Install: copy to ~/.config/opencode/plugin/oai-island.js (global plugin dir;
// verified loading on v2.0.18 via /api/plugin). See install-hooks.py.
//
// Plugin contract (verified against v2.0.18 source, packages/plugin/src/promise):
//   export default { id, setup(ctx) } — ctx.location.directory, ctx.event.subscribe()
//   (AsyncIterable of bus events), ctx.permission.hook("evaluate", cb) where cb
//   receives the PermissionEvaluation DIRECTLY ({sessionID, action, resources,
//   metadata, source, effect, message}) and mutates `effect` to decide.
// Hooks run sequentially on ONE shared object; leaving `effect` untouched on
// timeout keeps "ask" → opencode's own UI handles it (never wedges the agent).
import net from "node:net"
import path from "node:path"
import crypto from "node:crypto"

const socketPath = () => {
  const xdg = process.env.XDG_RUNTIME_DIR
  return (xdg && xdg.length > 0 ? xdg : "/tmp") + "/openagentisland.sock"
}
const PERM_TIMEOUT_MS = Math.max(5, Number(process.env.OAI_PERMISSION_TIMEOUT || 30)) * 1000
const CONNECT_TIMEOUT_MS = 2000

// One persistent socket connection for everything (status is fire-and-forget,
// permissions await a reply line). Reconnects lazily; null = island not there.
let conn = null
let connecting = null
let helloMsg = null // {type:"oc_dir", cwd} — re-sent on every fresh connect
const awaiting = new Map() // request_id → { resolve, timer }

function getConn() {
  if (conn && !conn.destroyed) return Promise.resolve(conn)
  if (connecting) return connecting
  connecting = new Promise((resolve) => {
    let settled = false
    const done = (c) => {
      if (settled) return
      settled = true
      connecting = null
      resolve(c)
    }
    const c = net.connect(socketPath())
    c.setTimeout(CONNECT_TIMEOUT_MS, () => {
      c.destroy()
      done(null)
    })
    let buf = ""
    c.on("connect", () => {
      conn = c
      // Island may have restarted — re-announce our directory so its recovery
      // poll watches us even before any new session event arrives.
      if (helloMsg) {
        try { c.write(JSON.stringify(helloMsg) + "\n") } catch {}
      }
      done(c)
    })
    c.on("timeout", () => {})
    c.on("error", () => {
      if (conn === c) conn = null
      done(null)
    })
    c.on("close", () => {
      if (conn === c) conn = null
    })
    c.on("data", (chunk) => {
      buf += chunk.toString()
      let idx
      while ((idx = buf.indexOf("\n")) !== -1) {
        const line = buf.slice(0, idx)
        buf = buf.slice(idx + 1)
        handleReply(line)
      }
    })
  })
  return connecting
}

function handleReply(line) {
  try {
    const obj = JSON.parse(line)
    if (obj.type === "permission_decision" && obj.request_id && awaiting.has(obj.request_id)) {
      const rec = awaiting.get(obj.request_id)
      awaiting.delete(obj.request_id)
      clearTimeout(rec.timer)
      rec.resolve(obj.decision === "allow" ? "allow" : "deny")
    }
  } catch {}
}

// Fire-and-forget write. Resolves true if handed to a live connection.
function send(obj) {
  return getConn().then((c) => {
    if (!c) return false
    return new Promise((resolve) => {
      try {
        c.write(JSON.stringify(obj) + "\n", () => resolve(true))
      } catch {
        resolve(false)
      }
    })
  }).catch(() => false)
}

function summarizeInput(input) {
  if (input === undefined || input === null) return ""
  let s = ""
  if (input.command !== undefined) s = String(input.command)
  else if (input.filePath !== undefined) s = String(input.filePath)
  else if (input.path !== undefined) s = String(input.path)
  else if (input.pattern !== undefined) s = String(input.pattern)
  else if (input.query !== undefined) s = String(input.query)
  else if (input.url !== undefined) s = String(input.url)
  else {
    try { s = JSON.stringify(input) } catch { s = "" }
  }
  s = s.replace(/\s+/g, " ").trim()
  return s.length > 80 ? s.slice(0, 79) + "…" : s
}

// Map an ask into the island's preview shape ({kind, command|path|old|new|body}).
// Observed real ask: action "shell", command in resources[0], metadata often absent.
function previewFor(ev) {
  const md = ev.metadata ?? {}
  const res0 = ev.resources && ev.resources.length > 0 ? String(ev.resources[0]) : ""
  const action = ev.action ?? ""
  if (action === "shell" || action === "bash")
    return { kind: "bash", command: md.command !== undefined ? String(md.command) : res0 }
  if (action === "edit")
    return {
      kind: "edit",
      path: md.path !== undefined ? String(md.path) : res0,
      old: md.oldString !== undefined ? String(md.oldString) : "",
      new: md.newString !== undefined ? String(md.newString) : (md.diff !== undefined ? String(md.diff) : ""),
    }
  if (action === "write")
    return {
      kind: "write",
      path: md.path !== undefined ? String(md.path) : res0,
      body: md.content !== undefined ? String(md.content) : (md.diff !== undefined ? String(md.diff) : ""),
    }
  return { kind: "generic", body: (ev.message ?? "") !== "" ? ev.message : res0 }
}

// Deterministic request_id shared by every plugin instance that sees the same
// ask, so duplicate island requests dedupe to one card.
function requestIdFor(ev) {
  const parts = [
    ev.sessionID ?? "",
    ev.action ?? "",
    (ev.resources ?? []).join(","),
    ev.source?.messageID ?? "",
    ev.source?.id ?? "",
  ]
  const key = parts.join("|")
  return "oc-" + crypto.createHash("sha1").update(key).digest("hex").slice(0, 16)
}

export default {
  id: "oai-island",
  setup: async (ctx) => {
    const dir = ctx.location?.directory ?? ""
    // Announce this project directory so the island's recovery poll knows to
    // watch it (covers asks evaluated before this location's hook registered,
    // and island restarts — the hello re-fires on every reconnect).
    if (dir) {
      helloMsg = { type: "oc_dir", cwd: dir }
      send(helloMsg)
    }
    const project = path.basename(dir)
    const toolNames = new Map() // tool-call id → tool name (from input.started)
    const sessionDirs = new Map() // sessionID → project directory (from session.created)
    const push = (msg) =>
      send(Object.assign({ type: "event", agent: "OpenCode" }, msg))

    const sub = ctx.event.subscribe()
    ;(async () => {
      try {
        for await (const event of sub) {
          try {
            const type = event.type
            const data = event.data ?? {}
            const sid = data.sessionID
            if (!sid) continue
            // The event's own directory wins: any location's instance may see
            // any session's events, so never stamp ctx.location onto them.
            const edir = event.location?.directory ?? sessionDirs.get(sid) ?? dir
            const base = {
              evt_id: event.id,
              session_id: "opencode:" + sid,
              cwd: edir,
              project: path.basename(edir),
              agent: "OpenCode",
              // the island orders sessions within a status by `ts`; without
              // it every OpenCode event ranked as epoch 0
              ts: Math.floor(Date.now() / 1000),
            }
            if (type === "session.created") {
              // Envelope location is often absent on execution events; the
              // session's own directory (from creation) is authoritative.
              const sdir = data.location?.directory ?? event.location?.directory ?? ""
              if (sdir)
                sessionDirs.set(sid, sdir)
              if (sessionDirs.size > 128)
                sessionDirs.clear()
            } else if (type === "session.deleted") {
              sessionDirs.delete(sid)
            }
            if (type === "session.inbox.enqueued") {
              if (data.item?.type === "user")
                await push(Object.assign(base, { event: "UserPromptSubmit", message: data.item?.payload?.text ?? "" }))
            } else if (type === "session.execution.started" || type === "session.step.started") {
              await push(Object.assign(base, { event: "opencode", status: "working" }))
            } else if (type === "session.tool.input.started") {
              if (data.id) toolNames.set(data.id, data.name ?? "")
              await push(Object.assign(base, { event: "opencode", status: "working", tool: data.name ?? "" }))
            } else if (type === "session.tool.called") {
              await push(Object.assign(base, {
                event: "opencode",
                status: "working",
                tool: toolNames.get(data.id) ?? "",
                summary: summarizeInput(data.input),
              }))
              if (toolNames.size > 64) toolNames.clear()
            } else if (type === "session.execution.succeeded" || type === "session.execution.failed") {
              await push(Object.assign(base, {
                event: "opencode",
                status: "done",
                ...(type === "session.execution.failed" ? { message: "failed" } : {}),
              }))
            } else if (type === "session.deleted") {
              await push(Object.assign(base, { event: "SessionEnd" }))
            }
          } catch {}
        }
      } catch {}
    })()

    if (ctx.permission?.hook) {
      try {
        await ctx.permission.hook("evaluate", async (ev) => {
          try {
            // Config (policy/config.json) already decided → never interfere.
            if (ev.effect !== "ask") return
            const request_id = requestIdFor(ev)
            const decision = await new Promise((resolve) => {
              const rec = { resolve, timer: null }
              awaiting.set(request_id, rec)
              rec.timer = setTimeout(() => {
                awaiting.delete(request_id)
                resolve(null) // timeout → leave "ask" → opencode's own UI
              }, PERM_TIMEOUT_MS)
                send({
                type: "permission_request",
                request_id,
                session_id: "opencode:" + (ev.sessionID ?? ""),
                agent: "OpenCode",
                cwd: dir,
                project,
                tool: ev.action ?? "",
                summary: (ev.message ?? "") !== "" ? ev.message : ((ev.resources ?? [])[0] ?? ""),
                preview: previewFor(ev),
              })
            })
            if (decision === "allow")
              ev.effect = "allow"
            else if (decision === "deny") {
              ev.effect = "deny"
              ev.message = (ev.message ?? "") !== "" ? ev.message : "Denied from the island"
            }
            // decision === null (timeout / island down) → leave "ask" untouched
          } catch {}
        })
      } catch {}
    }
  },
}