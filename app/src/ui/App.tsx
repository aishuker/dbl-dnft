import { useState } from 'react'
import { advanceDays, app, newSession, setActor, setColourBy, useApp, type ColourBy } from '../app/store.ts'
import { ActionList, ToastBar } from './Actions.tsx'
import { actorColour, fmtDate, fmtEur, useRead, Who } from './bits.tsx'
import { Feed } from './Feed.tsx'
import { Legend, MapView } from './MapView.tsx'
import { Panel } from './Panel.tsx'
import { ScenarioPanel } from './Scenario.tsx'

export function App() {
  const { phase, problem } = useApp()
  if (phase === 'loading') return <div className="splash"><div className="spinner" /><p>Reading the neighbourhood from the chain…</p></div>
  if (phase === 'error') return <div className="splash"><h2>The prototype could not start</h2><p>{problem}</p><p className="note">Start the local chain and the app with <code>scripts/prototype.sh</code>.</p></div>
  return (
    <div className="shell">
      <TopBar />
      <div className="left"><ScenarioPanel /><Feed /></div>
      <main><MapView /><Legend /><ToastBar /></main>
      <div className="right"><Panel /><ActionList /></div>
    </div>
  )
}

const COLOURS: [ColourBy, string][] = [['label', 'Energy label'], ['status', 'Status'], ['owner', 'Mine']]

function TopBar() {
  const { actor, colourBy, session, rev } = useApp()
  const [open, setOpen] = useState<'role' | 'session' | 'clock' | null>(null)
  const [confirming, setConfirming] = useState(false)
  const me = app.chain.actor(actor)
  const balance = useRead(() => app.chain.read<bigint>('eur', 'balanceOf', [me.address]), [actor])
  void rev
  const toggle = (which: typeof open) => setOpen(open === which ? null : which)
  return (
    <header className="top">
      <div className="brand"><b>Building records</b><span>Zuidwestkwadrant-Zuid · prototype</span></div>
      <span className="seg">{COLOURS.map(([id, name]) => <button key={id} className={colourBy === id ? 'on' : ''} onClick={() => setColourBy(id)}>{name}</button>)}</span>
      <span className="grow" />
      <button className="pill" onClick={() => toggle('clock')} title="The chain’s clock">{fmtDate(app.world.now)}</button>
      <button className="pill" onClick={() => toggle('session')}>Session</button>
      <button className="pill me" onClick={() => toggle('role')}><i style={{ background: actorColour(me.key) }} />Playing <b>{me.name}</b>{balance ? <span className="muted">{fmtEur(balance)}</span> : null}</button>
      {open === 'role' && <div className="pop roles" onMouseLeave={() => setOpen(null)}>
        {[['Institutions', (k: string) => !k.startsWith('owner') && k !== 'admin' && !k.endsWith('association')], ['Owners and buyers', (k: string) => k.startsWith('owner') || k.endsWith('association')]].map(([title, f]) =>
          <div key={title as string}><h5>{title as string}</h5>{app.chain.actors.filter((a) => (f as (k: string) => boolean)(a.key)).map((a) =>
            <button key={a.key} className={a.key === actor ? 'on' : ''} onClick={() => { setActor(a.key); setOpen(null) }}><Who id={a.key} /><small>{a.blurb}</small></button>)}</div>)}
      </div>}
      {open === 'clock' && <div className="pop clock" onMouseLeave={() => setOpen(null)}>
        <h5>Move the chain’s clock forward</h5><p className="note">Shows what changes with time alone: labels expire, voting periods and deadlines pass.</p>
        <div className="buttons">{[[1, '1 day'], [31, '1 month'], [365, '1 year'], [3653, '10 years']].map(([d, n]) => <button key={d} onClick={() => void advanceDays(d as number)}>+ {n}</button>)}</div></div>}
      {open === 'session' && <div className="pop session" onMouseLeave={() => setOpen(null)}>
        <h5>Session {session}</h5><p className="note">Everything done in this session is recorded, including what the contracts refused and what was looked at.</p>
        <div className="buttons"><a className="button" href="/api/export.csv">Export CSV</a><a className="button" href="/api/export.jsonl">Export full record</a></div>
        <div className="buttons">{confirming
          ? <><span className="note">The chain returns to the seeded neighbourhood. This session’s record stays on disk.</span><button className="danger" onClick={() => { void newSession('session'); setConfirming(false); setOpen(null) }}>Yes, start a new session</button><button onClick={() => setConfirming(false)}>No</button></>
          : <button className="danger" onClick={() => setConfirming(true)}>New session (reset the chain)</button>}</div></div>}
    </header>
  )
}
