// Runs a scenario. Each step is carried out by its role's script or waited for from a person, as the session
// sets it per role. With every role on 'script' this is a simulation; a different driver can later replace
// the fixed script without touching the actions or the record.
import { perform, type Ctx, type Params } from './actions.ts'
import type { Entry } from './session.ts'
import type { Script, Step } from './scenarios.ts'

export type Mode = 'human' | 'script'
export type RunStatus = 'running' | 'waiting' | 'stuck' | 'finished' | 'stopped'
export type RunState = {
  script: Script
  modes: Record<string, Mode>
  index: number
  status: RunStatus
  message?: string
  results: Record<string, 'done' | 'refused' | 'failed' | 'skipped'>
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))

export class Runner {
  state: RunState
  private bound: Record<string, string>
  private wake: (() => void) | null = null
  private once = false                     // carry out the current step by script, this one time
  private skipped = false
  private matched: Entry | null = null
  onChange: (state: RunState) => void = () => {}

  constructor(private cx: Ctx, script: Script, modes: Record<string, Mode>, private delay = 1200) {
    this.state = { script, modes: { ...modes }, index: 0, status: 'running', results: {} }
    this.bound = { ...script.cast }
  }

  // ---- controls
  setMode(role: string, mode: Mode) {
    this.state.modes[role] = mode
    void this.announce('modes', { modes: this.state.modes })
    this.poke()
  }
  doStep() { this.once = true; this.poke() }
  skip() { this.skipped = true; this.poke() }
  stop() { this.state.status = 'stopped'; this.poke() }
  /** Every new entry of the session record passes here; a person's action can complete the current step. */
  feed(entry: Entry) {
    if (entry.type === 'script' && entry.event === 'request' && entry.scenario === this.state.script.id) {
      const d = (entry.detail ?? {}) as { do?: string; role?: string; mode?: Mode }
      if (d.do === 'step') this.doStep()
      if (d.do === 'skip') this.skip()
      if (d.do === 'stop') this.stop()
      if (d.do === 'mode' && d.role && d.mode) this.setMode(d.role, d.mode)
      return
    }
    const s = this.current()
    if (!s || s.check || this.state.status !== 'waiting' || entry.type !== 'action' || entry.source !== 'human') return
    if (entry.actor === this.bound[s.role] && entry.action === s.action && !!entry.ok === ((s.expect ?? 'ok') === 'ok')) {
      this.matched = entry
      this.poke()
    }
  }

  current(): Step | undefined { return this.state.script.steps[this.state.index] }
  actorOf(step: Step): string | undefined { return step.role ? this.bound[step.role] : undefined }

  resolve(params: Params): Params {
    const out: Params = {}
    for (const [k, v] of Object.entries(params)) {
      if (!v.startsWith('$')) { out[k] = v; continue }
      const value = this.bound[v.slice(1)]
      if (value === undefined) throw new Error(`the script refers to ${v}, which no earlier step produced`)
      out[k] = this.cx.chain.byKey.get(value)?.address ?? value
    }
    return out
  }

  async run(): Promise<RunState> {
    const st = this.state
    await this.announce('start', {
      title: st.script.title, focus: st.script.focus, cast: st.script.cast, modes: st.modes,
      steps: st.script.steps.map((s) => ({ id: s.id, role: s.role, say: s.say, action: s.check ? undefined : s.action, expect: s.check ? undefined : s.expect })),
    })
    while (st.index < st.script.steps.length && st.status !== 'stopped') {
      const step = st.script.steps[st.index]
      if (this.skipped) { this.skipped = false; this.done(step, 'skipped'); continue }

      if (step.check) {
        const ok = await this.check(step)
        if (!ok) { await this.pause('stuck', `Check failed: ${step.say}`); continue }
        this.done(step, 'done'); continue
      }
      if (st.modes[step.role] === 'script' || this.once) {
        this.once = false
        this.set('running')
        if (this.delay) await sleep(this.delay)
        if ((st.status as RunStatus) === 'stopped') break
        let entry: Entry
        try {
          entry = await perform(this.cx, this.cx.chain.actor(this.bound[step.role]), step.action, this.resolve(step.params),
            { source: 'script', scenario: st.script.id, step: step.id })
        } catch (e) { await this.pause('stuck', String(e)); continue }
        if (!this.accept(step, entry)) {
          await this.pause('stuck', entry.ok ? 'This step was expected to be refused, but it went through.'
            : `The script’s step did not go through: ${entry.rejection?.plain ?? entry.error}`)
        }
        continue
      }
      // a person plays this role: wait for their action, a change of mode, or the facilitator
      this.matched = null
      await this.pause('waiting')
      if (this.matched) this.accept(step, this.matched)
    }
    if (st.status !== 'stopped') st.status = 'finished'
    this.onChange(st)
    await this.announce(st.status)
    return st
  }

  private accept(step: Step & { check?: undefined }, entry: Entry): boolean {
    const wanted = (step.expect ?? 'ok') === 'ok'
    if (!!entry.ok !== wanted) return false
    for (const [output, name] of Object.entries(step.save ?? {})) {
      if (entry.outputs?.[output]) this.bound[name] = entry.outputs[output]
    }
    this.done(step, wanted ? 'done' : 'refused')
    return true
  }

  private async check(step: Step & { check: string }): Promise<boolean> {
    const p = this.resolve(step.params)
    await this.cx.world.sync(this.cx.chain)
    let ok = false
    if (step.check === 'approved' || step.check === 'not_approved') {
      const approved = await this.cx.chain.read<boolean>('governance', 'isApproved', [BigInt(p.proposal)])
      ok = approved === (step.check === 'approved')
    } else if (step.check === 'owner') {
      ok = this.cx.world.owner.get(p.token)?.toLowerCase() === p.is.toLowerCase()
    } else if (step.check === 'status') {
      ok = String(this.cx.world.statusOf(p.token)) === p.is
    }
    await this.cx.backend.append({ type: 'script', event: 'check', scenario: this.state.script.id, step: step.id, ok, detail: { check: step.check, ...p } })
    return ok
  }

  private done(step: Step, result: RunState['results'][string]) {
    this.state.results[step.id] = result
    this.state.index++
    void this.announce('step', { step: step.id, result })
    this.state.message = undefined
    this.set('running')
  }
  private set(status: RunStatus, message?: string) {
    if (this.state.status === 'stopped') return
    this.state.status = status
    this.state.message = message
    this.onChange(this.state)
  }
  private async pause(status: RunStatus, message?: string) {
    this.set(status, message)
    const step = this.current()
    let params: Params | undefined
    try { params = step && !step.check ? this.resolve(step.params) : undefined } catch { /* shown when the step runs */ }
    await this.announce(status, { step: step?.id, actor: step && !step.check ? this.bound[step.role] : undefined,
      action: step && !step.check ? step.action : undefined, params, message })
    await new Promise<void>((r) => { this.wake = r })
    this.wake = null
  }
  private poke() { this.wake?.() }
  private announce(event: string, detail: Record<string, unknown> = {}) {
    return this.cx.backend.append({ type: 'script', event, scenario: this.state.script.id, detail: { index: this.state.index, ...detail } })
  }
}
