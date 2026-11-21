// Scenarios: each role is played by a person or by its script, and that can change at any step.
import { useMemo, useState } from 'react'
import { app, control, openForm, select, setActor, startScenario, useApp } from '../app/store.ts'
import type { Mode } from '../core/runner.ts'
import { SCENARIOS } from '../core/scenarios.ts'
import { Who } from './bits.tsx'

const SPEEDS: [string, number][] = [['Slow', 3000], ['Normal', 1400], ['Fast', 300]]

export function ScenarioPanel() {
  const run = useApp((s) => s.run)
  const live = run && !['finished', 'stopped'].includes(run.status)
  return live ? <Running /> : <Chooser last={run?.status} />
}

function Chooser({ last }: { last?: string }) {
  const rev = useApp((s) => s.rev)
  const [id, setId] = useState<string | null>(null)
  const [modes, setModes] = useState<Record<string, Mode>>({})
  const [delay, setDelay] = useState(1400)
  const def = SCENARIOS.find((s) => s.id === id)
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const preview = useMemo(() => { if (!def) return null; try { return { script: def.build(app.world, app.chain) } } catch (e) { return { problem: String(e instanceof Error ? e.message : e) } } }, [def, rev])
  const script = preview && 'script' in preview ? preview.script : null
  const all = (m: Mode) => script && setModes(Object.fromEntries(script.roles.map((r) => [r, m])))
  return (
    <div className="scenario">
      <h4>Scenarios</h4>
      {last && <p className="note">The last scenario {last === 'finished' ? 'ran to its end' : 'was stopped'}. Start a new session to return to the starting state.</p>}
      <div className="rows">{SCENARIOS.filter((s) => !id || s.id === id).map((s) => <button key={s.id} className={'row scen' + (s.id === id ? ' on' : '')} onClick={() => { setId(s.id === id ? null : s.id); setModes({}) }}>
        <b>{s.id}</b><span><strong>{s.title}</strong><small>{s.summary}</small></span></button>)}</div>
      {preview && 'problem' in preview && <p className="result bad"><span>{preview.problem}</span></p>}
      {script && <>
        <div className="cast-head"><span>Who plays what in <button className="link" onClick={() => { select(script.focus, 'scenario'); app.flyTo(script.focus) }}>{app.world.nameOf(script.focus)}</button></span>
          <span><button className="link" onClick={() => all('human')}>all people</button> · <button className="link" onClick={() => all('script')}>all scripts</button></span></div>
        <div className="rows">{script.roles.map((r) => <div key={r} className="row"><Who id={script.cast[r]} small /><span className="muted grow">{script.steps.filter((s) => s.role === r).length} steps</span>
          <ModeSwitch mode={modes[r] ?? 'script'} onChange={(m) => setModes({ ...modes, [r]: m })} /></div>)}</div>
        <div className="buttons"><button className="primary" onClick={() => void startScenario(script.id, Object.fromEntries(script.roles.map((r) => [r, modes[r] ?? 'script'])), delay)}>Start</button>
          <span className="seg">{SPEEDS.map(([n, d]) => <button key={n} className={d === delay ? 'on' : ''} onClick={() => setDelay(d)}>{n}</button>)}</span></div>
      </>}
    </div>
  )
}

function ModeSwitch({ mode, onChange }: { mode: Mode; onChange: (m: Mode) => void }) {
  return <span className="seg"><button className={mode === 'human' ? 'on' : ''} onClick={() => onChange('human')}>Person</button><button className={mode === 'script' ? 'on' : ''} onClick={() => onChange('script')}>Script</button></span>
}

function Running() {
  const run = useApp((s) => s.run)!
  const actor = useApp((s) => s.actor)
  const [showRoles, setShowRoles] = useState(false)
  const w = run.waiting
  const mine = w?.actor === actor
  return (
    <div className="scenario">
      <header className="run-head"><h4>{run.scenario} · {run.title}</h4><button className="mini" onClick={() => void control(run.scenario, { do: 'stop' })}>Stop</button></header>
      <div className="progress"><i style={{ width: `${(100 * run.index) / run.steps.length}%` }} /></div>
      {run.status === 'waiting' && w && <div className={'turn' + (mine ? ' mine' : '')}>
        <b>{mine ? 'Your turn' : <>Waiting for <Who id={w.actor} small /></>}</b>
        <div className="buttons">
          {mine ? <button className="primary" onClick={() => openForm(w.action!, w.params ?? {})}>Open this step</button>
                : <button onClick={() => setActor(w.actor!)}>Switch to this role</button>}
          <button onClick={() => void control(run.scenario, { do: 'step' })}>Let the script do it</button>
          <button onClick={() => void control(run.scenario, { do: 'skip' })}>Skip</button></div></div>}
      {run.status === 'stuck' && <div className="turn stuck"><b>The scenario stopped here</b><span>{run.message}</span>
        <div className="buttons"><button onClick={() => void control(run.scenario, { do: 'step' })}>Try again</button><button onClick={() => void control(run.scenario, { do: 'skip' })}>Skip</button></div></div>}
      <ol className="steps">{run.steps.map((s, i) => { const result = run.results[s.id]; const now = i === run.index; return (
        <li key={s.id} ref={now ? (el) => el?.scrollIntoView({ block: 'nearest', behavior: 'smooth' }) : undefined} className={(result ?? (now ? 'now' : 'todo')) + (s.expect === 'refused' ? ' expects-no' : '')}>
          <span className="mark">{result === 'done' ? '✓' : result === 'refused' ? '⊘' : result === 'skipped' ? '–' : now ? '▸' : ''}</span>
          <div>{s.role ? <Who id={run.cast[s.role]} small /> : <span className="who small"><i style={{ background: '#8b93a7' }} />Check</span>}
            {s.role && <em>{run.modes[s.role] === 'human' ? 'person' : 'script'}</em>}<p>{s.say}</p></div></li>) })}</ol>
      <button className="link" onClick={() => setShowRoles(!showRoles)}>{showRoles ? 'Hide' : 'Change'} who plays what</button>
      {showRoles && <div className="rows">{Object.keys(run.modes).map((r) => <div key={r} className="row"><Who id={run.cast[r]} small /><span className="grow" />
        <ModeSwitch mode={run.modes[r]} onChange={(m) => void control(run.scenario, { do: 'mode', role: r, mode: m })} /></div>)}</div>}
    </div>
  )
}
