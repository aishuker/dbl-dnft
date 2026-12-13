// Browser-side state: the connection, the session stream, who the viewer is playing, and what is selected.
import { create } from 'zustand'
import { perform, type Ctx, type Params } from '../core/actions.ts'
import { Chain } from '../core/chain.ts'
import { Runner, type Mode } from '../core/runner.ts'
import { SCENARIOS } from '../core/scenarios.ts'
import type { Backend, Entry } from '../core/session.ts'
import { World } from '../core/world.ts'

const CLIENT = (() => {
  let id = sessionStorage.getItem('client')
  if (!id) { id = Math.random().toString(36).slice(2, 8); sessionStorage.setItem('client', id) }
  return id
})()

class HttpBackend implements Backend {
  async append(entry: Entry) {
    await fetch('/api/log', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ...entry, client: CLIENT }) })
  }
  async pull(): Promise<Entry[]> { return [] }           // the store polls the stream itself
}

export type StepView = { id: string; role?: string; say: string; action?: string; expect?: string }
export type RunView = {
  scenario: string; title: string; focus?: string; cast: Record<string, string>; modes: Record<string, Mode>; steps: StepView[]
  index: number; status: string; message?: string; results: Record<string, string>
  waiting?: { step: string; actor?: string; action?: string; params?: Params }
}
export type ColourBy = 'label' | 'owner' | 'status'
export type Toast = { ok: boolean; title: string; text: string; gas?: string } | null

type State = {
  phase: 'loading' | 'ready' | 'error'
  problem?: string
  actor: string
  building: string | null
  token: string | null            // the selected building or unit
  tab: string
  colourBy: ColourBy
  rev: number
  session: string
  entries: Entry[]
  run: RunView | null
  toast: Toast
  form: { action: string; params: Params } | null
  busy: boolean
}

export const useApp = create<State>(() => ({
  phase: 'loading', actor: new URLSearchParams(location.search).get('role') ?? 'notary', building: null, token: null,
  tab: 'overview', colourBy: 'label', rev: 0, session: '', entries: [], run: null, toast: null, form: null, busy: false,
}))
const set = useApp.setState
const get = useApp.getState

export const app = {
  chain: null as unknown as Chain, world: null as unknown as World, cx: null as unknown as Ctx,
  backend: new HttpBackend(), runner: null as Runner | null, footprints: null as any, flyTo: (_building: string) => {},
}

// ---------------------------------------------------------------- start-up and the two polling loops
export async function boot() {
  try {
    const json = (name: string) => fetch(`/neighbourhood/${name}`).then((r) => r.json())
    const [index, v1, v2, footprints] = await Promise.all([json('index.json'), json('passports_v1.json'), json('passports_v2.json'), json('buildings.geojson')])
    app.footprints = footprints
    app.chain = await new Chain(`http://${location.hostname}:8545`).init()
    app.world = new World(index, v1, v2)
    app.cx = { chain: app.chain, world: app.world, backend: app.backend }
    await app.world.sync(app.chain)
    let info = await fetch('/api/session').then((r) => r.json())
    if (!info.snapshot) info = await newSession('session', false)
    set({ phase: 'ready', session: '', rev: app.world.revision })
    await pull()
    setInterval(() => { void tick() }, 1000)
  } catch (e) {
    set({ phase: 'error', problem: e instanceof Error ? e.message : String(e) })
  }
}

let seq = 0
let pulling = false
async function pull() {
  if (pulling) return
  pulling = true
  try {
    const current = get().session
    const data = await fetch(`/api/log?after=${seq}&session=${encodeURIComponent(current)}`).then((r) => r.json())
    const changed = data.id !== current
    if (changed) {                                    // a new session started (possibly in another browser)
      seq = 0
      app.runner?.stop(); app.runner = null
      app.world.lastBlock = -1n; (app.world as any).rewind(BigInt(data.snapshotBlock ?? 0))
      await app.world.sync(app.chain)
    }
    const fresh: Entry[] = data.entries
    for (const e of fresh) {
      seq = Math.max(seq, e.seq ?? 0)
      if (e.type === 'store') {
        if (e.kind === 'doc') app.world.docs.set(e.key!, e.value)
        if (e.kind === 'note') app.world.notes.set(e.key!, e.value as string)
        if (e.kind === 'label') app.world.labels.set(e.key!, e.value as any)
      }
      if (e.client !== undefined || e.type === 'script') app.runner?.feed(e)
    }
    if (changed || fresh.length) {
      const entries = (changed ? [] : get().entries).concat(fresh.filter((e) => e.type !== 'store'))
      set({ session: data.id, entries, run: deriveRun(entries), rev: app.world.revision })
    }
  } finally { pulling = false }
}

async function tick() {
  try {
    if (await app.world.sync(app.chain)) set({ rev: app.world.revision })
    await pull()
  } catch { /* the chain or the server is briefly away; the next tick tries again */ }
}

function deriveRun(entries: Entry[]): RunView | null {
  let run: RunView | null = null
  for (const e of entries) {
    if (e.type !== 'script' || e.event === 'request' || e.event === 'check') continue
    const d = (e.detail ?? {}) as any
    if (e.event === 'start') {
      run = { scenario: e.scenario!, title: d.title, focus: d.focus, cast: d.cast, modes: d.modes, steps: d.steps, index: 0, status: 'running', results: {} }
      continue
    }
    if (!run || run.scenario !== e.scenario) continue
    if (e.event === 'modes') { run.modes = d.modes; continue }
    if (e.event === 'step') { run.results[d.step] = d.result; run.index = Math.max(run.index, run.steps.findIndex((s) => s.id === d.step) + 1); run.status = 'running'; run.waiting = undefined; run.message = undefined; continue }
    run.status = e.event!
    run.message = d.message
    run.waiting = e.event === 'waiting' || e.event === 'stuck' ? { step: d.step, actor: d.actor, action: d.action, params: d.params } : undefined
  }
  return run
}

// ---------------------------------------------------------------- what the screens call
export const ui = (event: string, detail: Record<string, unknown> = {}) =>
  void app.backend.append({ type: 'ui', actor: get().actor, event, detail, chainTime: app.world?.now })

export function setActor(key: string) { set({ actor: key, form: null }); ui('role', { role: key }) }
export function select(token: string | null, from = 'map') {
  if (!token) { set({ building: null, token: null, form: null }); return }
  const building = app.world.buildingOf(token)
  set({ building, token, form: null, tab: get().building === building ? get().tab : 'overview' })
  ui('select', { token, kind: app.world.isUnit(token) ? 'unit' : 'building', from })
}
export function setTab(tab: string) { set({ tab }); ui('tab', { tab }) }
export function setColourBy(colourBy: ColourBy) { set({ colourBy }); ui('colour', { by: colourBy }) }
export function openForm(action: string, params: Params = {}) { set({ form: { action, params }, toast: null }); ui('open_action', { action }) }
export const closeForm = () => set({ form: null })
export const dismissToast = () => set({ toast: null })

/** A person carries out an action as the role they are playing. */
export async function act(action: string, params: Params) {
  set({ busy: true, toast: null })
  try {
    const entry = await perform(app.cx, app.chain.actor(get().actor), action, params, { source: 'human' })
    set({
      rev: app.world.revision, form: entry.ok ? null : get().form,
      toast: entry.ok ? { ok: true, title: 'Done', text: `${entry.txs!.length} transaction${entry.txs!.length === 1 ? '' : 's'}`, gas: entry.gas }
        : { ok: false, title: entry.rejection ? 'Refused by the contracts' : 'Not attempted', text: entry.rejection?.plain.replace(/^Refused: /, '') ?? entry.error ?? '' },
    })
    await pull()
  } finally { set({ busy: false }) }
}

export async function startScenario(id: string, modes: Record<string, Mode>, delay: number) {
  const def = SCENARIOS.find((s) => s.id === id)!
  await app.world.sync(app.chain)
  const script = def.build(app.world, app.chain)
  app.runner?.stop()
  const runner = new Runner(app.cx, script, modes, delay)
  app.runner = runner
  select(script.focus, 'scenario'); app.flyTo(script.focus)
  void runner.run().then(() => { if (app.runner === runner) app.runner = null })
  setTimeout(() => void pull(), 150)
}
/** Works from every browser: the one that runs the scenario picks the request up from the stream. */
export const control = (scenario: string, detail: Record<string, unknown>) =>
  app.backend.append({ type: 'script', event: 'request', scenario, detail }).then(() => pull())

export async function newSession(label: string, reset = true) {
  if (reset) {
    const info = await fetch('/api/session').then((r) => r.json())
    app.runner?.stop(); app.runner = null
    if (info.snapshot) {
      await app.chain.revert(info.snapshot)
      await app.chain.setTime((info.snapshotTime ?? app.world.now) + 1)
    }
  }
  const snapshot = await app.chain.snapshot()
  const block = await app.chain.pub.getBlock({ blockTag: 'latest' })
  const info = await fetch('/api/session', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ new: true, label, client: CLIENT, snapshot, snapshotBlock: Number(block.number), snapshotTime: Number(block.timestamp) }),
  }).then((r) => r.json())
  if (reset) { set({ toast: null, form: null }); await pull() }
  return info
}

export async function advanceDays(days: number) {
  await app.chain.advanceTime(days * 86400)
  await app.world.sync(app.chain)
  await app.backend.append({ type: 'time', event: 'advance', detail: { days }, chainTime: app.world.now })
  set({ rev: app.world.revision })
}
