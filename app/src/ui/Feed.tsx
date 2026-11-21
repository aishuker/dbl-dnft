// The session record as it grows: who did what, and what the contracts answered.
import { app, select, useApp } from '../app/store.ts'
import { ACTION_BY_ID } from '../core/actions.ts'
import type { Entry } from '../core/session.ts'
import { fmtGas, Who } from './bits.tsx'

const subject = (e: Entry) => e.params?.property ?? e.params?.unit ?? e.params?.building

export function Feed() {
  const entries = useApp((s) => s.entries)
  const shown = entries.filter((e) => e.type === 'action' || e.type === 'time' || (e.type === 'session' && e.event === 'start')
    || (e.type === 'script' && ['start', 'finished', 'stopped'].includes(e.event ?? ''))).slice(-80).reverse()
  const actions = entries.filter((e) => e.type === 'action')
  return (
    <div className="feed">
      <header><h4>Session record</h4><span className="muted">{actions.length} actions · {actions.filter((e) => !e.ok).length} refused</span></header>
      {shown.length === 0 && <p className="note">Nothing has happened in this session yet.</p>}
      <ul>{shown.map((e) => <li key={e.seq} className={e.type === 'action' ? (e.ok ? 'ok' : 'no') : 'meta'} onClick={() => { const t = subject(e); if (t && app.world.owner.has(t)) { select(t, 'feed'); app.flyTo(app.world.buildingOf(t)) } }}>
        {e.type === 'action' ? <>
          <div><Who id={e.actor} small /><span className="what">{ACTION_BY_ID.get(e.action!)?.title ?? e.action}</span>{e.source === 'script' && <em>script</em>}</div>
          <div className="sub">{subject(e) ? app.world.nameOf(subject(e)!) + ' · ' : ''}{e.ok ? `done${fmtGas(e.gas) ? ' · ' + fmtGas(e.gas) : ''}` : (e.rejection?.plain ?? `Not attempted: ${e.error}`)}</div></>
        : e.type === 'time' ? <div className="sub">The clock moved {String((e.detail as any)?.days)} day(s) forward</div>
        : e.type === 'session' ? <div className="sub">Session started from the seeded neighbourhood</div>
        : <div className="sub">Scenario {e.scenario} {e.event === 'start' ? 'started' : e.event}</div>}
      </li>)}</ul>
    </div>
  )
}
