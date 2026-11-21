// The session record on disk. One JSON line per entry in sessions/<id>.jsonl; every browser of a session
// writes to it and reads from it, so all participants see the same stream.
import { appendFileSync, mkdirSync } from 'node:fs'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { join } from 'node:path'
import type { Plugin } from 'vite'

type Session = { id: string; snapshot?: string; snapshotBlock?: number; snapshotTime?: number; entries: any[] }

export function sink(dir: string): Plugin {
  mkdirSync(dir, { recursive: true })
  const fresh = (label = 'session'): Session =>
    ({ id: `${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-')}_${label.replace(/[^a-zA-Z0-9-]/g, '') || 'session'}`, entries: [] })
  let session = fresh()

  const body = (req: IncomingMessage) => new Promise<any>((resolve) => {
    let text = ''
    req.on('data', (c) => { text += c })
    req.on('end', () => { try { resolve(text ? JSON.parse(text) : {}) } catch { resolve({}) } })
  })
  const send = (res: ServerResponse, data: unknown, type = 'application/json') => {
    res.setHeader('Content-Type', type)
    res.end(typeof data === 'string' ? data : JSON.stringify(data))
  }
  const info = () => ({ id: session.id, snapshot: session.snapshot, snapshotBlock: session.snapshotBlock, snapshotTime: session.snapshotTime, count: session.entries.length })
  const add = (entry: any) => {
    const full = { seq: session.entries.length + 1, at: new Date().toISOString(), ...entry }
    session.entries.push(full)
    appendFileSync(join(dir, `${session.id}.jsonl`), JSON.stringify(full) + '\n')
    return full
  }
  const csv = () => {
    const cols = ['seq', 'at', 'client', 'chainTime', 'type', 'actor', 'action', 'source', 'scenario', 'step', 'ok', 'refusal', 'reason', 'gas', 'ms', 'event', 'params', 'detail']
    const cell = (v: unknown) => { const s = v === undefined || v === null ? '' : String(v); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s }
    const rows = session.entries.filter((e) => e.type !== 'store').map((e) => [e.seq, e.at, e.client, e.chainTime, e.type, e.actor, e.action, e.source,
      e.scenario, e.step, e.ok, e.rejection?.error, e.rejection?.plain ?? e.error, e.gas, e.ms, e.event,
      e.params ? JSON.stringify(e.params) : '', e.detail ? JSON.stringify(e.detail) : ''].map(cell).join(','))
    return [cols.join(','), ...rows].join('\n') + '\n'
  }

  return {
    name: 'session-sink',
    configureServer(server) {
      server.middlewares.use(async (req, res, next) => {
        const url = new URL(req.url ?? '/', 'http://x')
        if (!url.pathname.startsWith('/api/')) return next()
        if (url.pathname === '/api/session' && req.method === 'GET') return send(res, info())
        if (url.pathname === '/api/session' && req.method === 'POST') {
          const b = await body(req)
          if (b.new) session = fresh(b.label)
          if (b.snapshot) { session.snapshot = b.snapshot; session.snapshotBlock = b.snapshotBlock; session.snapshotTime = b.snapshotTime }
          if (b.new) add({ type: 'session', event: 'start', client: b.client, detail: { label: b.label, snapshotBlock: b.snapshotBlock } })
          return send(res, info())
        }
        if (url.pathname === '/api/log' && req.method === 'POST') return send(res, { seq: add(await body(req)).seq })
        if (url.pathname === '/api/log' && req.method === 'GET') {
          const after = Number(url.searchParams.get('after') ?? 0)
          return send(res, { ...info(), entries: url.searchParams.get('session') === session.id ? session.entries.slice(after) : session.entries })
        }
        if (url.pathname === '/api/export.csv') {
          res.setHeader('Content-Disposition', `attachment; filename="${session.id}.csv"`)
          return send(res, csv(), 'text/csv')
        }
        if (url.pathname === '/api/export.jsonl') {
          res.setHeader('Content-Disposition', `attachment; filename="${session.id}.jsonl"`)
          return send(res, session.entries.map((e) => JSON.stringify(e)).join('\n') + '\n', 'application/x-ndjson')
        }
        res.statusCode = 404
        send(res, { error: 'not found' })
      })
    },
  }
}
