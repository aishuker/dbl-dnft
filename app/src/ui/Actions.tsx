// What the current role can do with the selection, and the form an action is carried out with.
import { useEffect, useState } from 'react'
import { act, app, closeForm, dismissToast, openForm, useApp } from '../app/store.ts'
import { ACTION_BY_ID, ACTIONS, type Param, type Params } from '../core/actions.ts'
import { LABEL_CLASSES } from '../core/world.ts'
import { fmtEur, fmtGas } from './bits.tsx'

/** Values the selection suggests for an action's parameters. */
function suggest(action: string, given: Params): Params {
  const { token, building } = useApp.getState()
  const w = app.world
  const def = ACTION_BY_ID.get(action)!
  const out: Params = {}
  for (const p of def.params) {
    let v = given[p.name] ?? ''
    if (!v) {
      if (p.type === 'property') v = token ?? ''
      else if (p.type === 'building') v = building ?? ''
      else if (p.type === 'unit' && !p.optional) v = token && w.isUnit(token) ? token : building ? w.buildings.get(building)?.units[0] ?? '' : ''
      else if (p.type === 'proposal') v = building ? w.proposalsOf(building)[0]?.id ?? '' : ''
      else if (p.type === 'sale') v = (token && w.openSaleOf(token)?.id) || [...w.sales.values()].reverse().find((s) => s.state === 'open')?.id || ''
      else if (p.type === 'component') v = token ? w.componentsIn(token)[0]?.id ?? '' : ''
      else v = p.initial ?? ''
    }
    out[p.name] = v
  }
  return out
}

export function ActionList() {
  const { actor, building, form } = useApp()
  const [all, setAll] = useState(false)
  const me = app.chain.actor(actor)
  const list = ACTIONS.filter((a) => all || a.roles.includes(me.kind))
  const groups = [...new Set(list.map((a) => a.group))]
  if (form) return <ActionForm />
  return (
    <div className="actions">
      <header><h4>{all ? 'Every action' : `What ${me.name} can do`}</h4>
        <label className="toggle" title="Try actions outside your role and see what the contracts say"><input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} />show every action</label></header>
      {!building && <p className="note">Pick a building first; most actions concern one.</p>}
      {list.length === 0 && <p className="note">This role has no actions of its own in the scenarios.</p>}
      {groups.map((g) => <div key={g} className="group"><span>{g}</span><div>{list.filter((a) => a.group === g).map((a) =>
        <button key={a.id} className={'action' + (a.roles.includes(me.kind) ? '' : ' foreign')} title={a.checks} onClick={() => openForm(a.id)}>{a.title}</button>)}</div></div>)}
    </div>
  )
}

function ActionForm() {
  const { form, actor, busy, toast, rev } = useApp()
  const def = ACTION_BY_ID.get(form!.action)!
  const [values, setValues] = useState<Params>(() => suggest(form!.action, form!.params))
  useEffect(() => { setValues(suggest(form!.action, form!.params)) }, [form])
  void rev
  const me = app.chain.actor(actor)
  const missing = def.params.some((p) => !p.optional && !values[p.name])
  return (
    <div className="actions form">
      <header><h4>{def.title}</h4><button className="x" onClick={closeForm} aria-label="Back">×</button></header>
      <p className="checks"><b>The contracts check:</b> {def.checks}</p>
      {def.params.map((p) => <label key={p.name} className="field"><span>{p.label}</span><Input p={p} value={values[p.name] ?? ''} onChange={(v) => setValues({ ...values, [p.name]: v })} /></label>)}
      {toast && !toast.ok && <div className="result bad"><b>{toast.title}</b><span>{toast.text}</span></div>}
      <div className="buttons"><button className="primary" disabled={busy || missing} onClick={() => void act(def.id, values)}>{busy ? 'Sending…' : `Do this as ${me.name}`}</button><button onClick={closeForm}>Cancel</button></div>
    </div>
  )
}

function Input({ p, value, onChange }: { p: Param; value: string; onChange: (v: string) => void }) {
  const w = app.world
  const { building, actor } = useApp.getState()
  const pick = (options: [string, string][]) => {
    const opts = value && !options.some(([v]) => v === value) ? [[value, w.nameOf(value)] as [string, string], ...options] : options
    return <select value={value} onChange={(e) => onChange(e.target.value)}><option value="">{p.optional ? '—' : 'choose…'}</option>{opts.map(([v, n]) => <option key={v} value={v}>{n}</option>)}</select>
  }
  const b = building ? w.buildings.get(building) : undefined
  const units: [string, string][] = (b?.units ?? []).map((u) => [u, `Unit …${w.units.get(u)!.vbo.slice(-6)} · ${app.chain.nameOf(w.owner.get(u) ?? '')}`])
  switch (p.type) {
    case 'property': return pick([...(b ? [[b.id, `Building …${b.pand.slice(-6)}`] as [string, string]] : []), ...units])
    case 'building': return pick(b ? [[b.id, `Building …${b.pand.slice(-6)}`]] : [])
    case 'unit': return pick(units)
    case 'actor': return pick(app.chain.actors.filter((a) => a.key !== 'admin').map((a) => [a.address, a.name]))
    case 'class': return pick(LABEL_CLASSES.map((c) => [c, c]))
    case 'decision': return pick([['shared_parts', 'Shared parts (more than half of the shares)'], ['deconstruction', 'Demolition (every owner)'], ['renovation', 'Renovation of occupied homes (majority and occupants)']])
    case 'proposal': return pick([...w.proposals.values()].reverse().filter((x) => !building || x.building === building).map((x) => [x.id, `#${x.id} ${w.describeKind(x.action)} · ${w.notes.get(x.payloadHash) ?? ''}`]))
    case 'sale': return pick([...w.sales.values()].reverse().filter((s) => s.state !== 'settled').map((s) => [s.id, `#${s.id} ${w.nameOf(s.token)} · ${fmtEur(s.price)} · ${s.state}`]))
    case 'component': {
      const here = b ? [b.id, ...b.units].flatMap((t) => w.componentsIn(t)) : []
      const mine = w.heldBy(app.chain.actor(actor).address)
      const others = [...w.components.values()].filter((c) => !here.includes(c) && !mine.includes(c))
      return pick([...here.map((c) => [c.id, `${c.uid} · in ${w.nameOf(c.parent!)}`] as [string, string]), ...mine.map((c) => [c.id, `${c.uid} · held by you`] as [string, string]),
        ...others.map((c) => [c.id, `${c.uid} · ${c.parent ? 'in ' + w.nameOf(c.parent) : 'held by ' + app.chain.nameOf(c.holder)}`] as [string, string])])
    }
    case 'eur': case 'days': case 'number': return <input type="number" min="0" value={value} onChange={(e) => onChange(e.target.value)} />
    default: return <input type="text" value={value} onChange={(e) => onChange(e.target.value)} />
  }
}

export function ToastBar() {
  const { toast, form } = useApp()
  useEffect(() => { if (toast?.ok) { const t = setTimeout(dismissToast, 6000); return () => clearTimeout(t) } }, [toast])
  if (!toast || (!toast.ok && form)) return null
  return <div className={'toast ' + (toast.ok ? 'good' : 'bad')} onClick={dismissToast}><b>{toast.title}</b><span>{toast.text}{toast.gas ? ` · ${fmtGas(toast.gas)}` : ''}</span></div>
}
