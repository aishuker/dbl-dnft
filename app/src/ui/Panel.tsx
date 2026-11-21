// The building view: what the chain holds about the selected building or unit.
import { useState } from 'react'
import { app, openForm, select, setTab, useApp } from '../app/store.ts'
import { KIND, NAMES } from '../core/chain.ts'
import { STATUS, type Proposal, type Sale } from '../core/world.ts'
import { attState, Empty, fmtDate, fmtEur, LABEL_COLOUR, LabelChip, Section, shortCid, StatusChip, useRead, Who } from './bits.tsx'

const TABS = [['overview', 'Overview'], ['units', 'Units'], ['record', 'Record'], ['components', 'Components'], ['decisions', 'Decisions'], ['sale', 'Sale']]

export function Panel() {
  const { building, token, tab } = useApp()
  useApp((s) => s.rev)
  const w = app.world
  if (!building || !token) return <Neighbourhood />
  const b = w.buildings.get(building)
  if (!b) return <Neighbourhood />
  const unit = w.units.get(token)
  const counts: Record<string, number> = {
    units: b.units.length, record: w.attestationsOf(token).length,
    components: [token, ...(unit ? [] : b.units)].reduce((n, t) => n + w.componentsIn(t).length, 0),
    decisions: w.proposalsOf(building).length, sale: w.salesOf(token).filter((s) => s.state === 'open').length + (w.statusOf(token) === 1 ? 1 : 0),
  }
  return (
    <aside className="panel">
      <header className="panel-head">
        <button className="x" onClick={() => select(null)} aria-label="Close">×</button>
        <div className="crumbs">
          <button className={unit ? 'link' : 'here'} onClick={() => select(building, 'crumb')}>Building …{b.pand.slice(-6)}</button>
          {unit && <><span>›</span><span className="here">Unit …{unit.vbo.slice(-6)}</span></>}
        </div>
        <div className="facts">
          <StatusChip token={token} />
          {unit ? <><LabelChip unit={token} /><span>{unit.area ?? '—'} m²</span><span>{unit.use}</span></>
                : <><span>built {b.year ?? '—'}</span><span>{b.units.length} unit{b.units.length === 1 ? '' : 's'}</span></>}
        </div>
        <div className="owner">Owner <Who id={w.owner.get(token)} /></div>
      </header>
      <nav className="tabs">{TABS.map(([id, name]) => (
        <button key={id} className={tab === id ? 'on' : ''} onClick={() => setTab(id)}>{name}{counts[id] ? <b>{counts[id]}</b> : null}</button>))}
      </nav>
      <div className="panel-body">
        {tab === 'overview' && <Overview token={token} building={building} />}
        {tab === 'units' && <Units building={building} token={token} />}
        {tab === 'record' && <Record token={token} />}
        {tab === 'components' && <Components token={token} building={building} />}
        {tab === 'decisions' && <Decisions building={building} />}
        {tab === 'sale' && <SaleTab token={token} />}
      </div>
    </aside>
  )
}

function Neighbourhood() {
  useApp((s) => s.rev)
  const actor = useApp((s) => s.actor)
  const w = app.world
  const counts = new Map<string, number>()
  let valid = 0, expired = 0
  for (const u of w.units.keys()) {
    const l = w.labelOf(u)
    if (l?.valid && l.label) { valid++; const c = l.label.cls.startsWith('A') ? 'A' : l.label.cls; counts.set(c, (counts.get(c) ?? 0) + 1) }
    else if (l) expired++
  }
  const mine = w.ownedBy(app.chain.actor(actor).address)
  const myBuildings = [...new Set(mine.map((t) => w.buildingOf(t)))]
  return (
    <aside className="panel">
      <header className="panel-head"><div className="crumbs"><span className="here">Zuidwestkwadrant-Zuid</span></div>
        <div className="facts"><span>{w.buildings.size} buildings</span><span>{w.units.size} units</span><span>{w.components.size} components</span></div></header>
      <div className="panel-body">
        <Section title="Energy labels that count today">
          <div className="bar">{['A', 'B', 'C', 'D', 'E', 'F', 'G'].map((c) => counts.get(c) ? <i key={c} style={{ flex: counts.get(c), background: LABEL_COLOUR[c] }} title={`${c}: ${counts.get(c)}`}>{c}</i> : null)}</div>
          <p className="note">{valid} valid, {expired} expired or withdrawn, {w.units.size - valid - expired} units without a label. A label stops counting on its last day without any transaction.</p>
        </Section>
        <Section title={`Held by ${app.chain.actor(actor).name}`}>
          {mine.length === 0 ? <Empty>This role holds no property tokens.</Empty> : <>
            <p className="note">{mine.length} tokens in {myBuildings.length} buildings.</p>
            <div className="rows">{myBuildings.slice(0, 40).map((t) => (
              <button key={t} className="row" onClick={() => { select(t, 'mine'); app.flyTo(t) }}>
                <span>Building …{w.buildings.get(t)?.pand.slice(-6)}</span><span className="muted">{mine.filter((m) => w.buildingOf(m) === t).length} token(s)</span><StatusChip token={t} /></button>))}</div></>}
        </Section>
        <p className="hint">Pick a building on the map to see its record and what your role can do there.</p>
      </div>
    </aside>
  )
}

function Overview({ token, building }: { token: string; building: string }) {
  const w = app.world
  const prop = useRead(() => app.chain.read<{ cid: string }>('registry', 'propertyOf', [BigInt(token)]), [token])
  const [open, setOpen] = useState(false)
  const doc = prop ? w.docs.get(prop.cid) : undefined
  const b = w.buildings.get(building)!
  const total = b.units.reduce((n, u) => n + (w.units.get(u)?.share ?? 0), 0)
  const owners = new Map<string, number>()
  for (const u of b.units) { const o = w.owner.get(u)!; owners.set(o, (owners.get(o) ?? 0) + (w.units.get(u)?.share ?? 0)) }
  return <>
    <Section title="Record on the token">
      <dl className="kv">
        <dt>Points to</dt><dd className="mono" title={prop?.cid}>{prop ? shortCid(prop.cid) : '…'}</dd>
        <dt>Version</dt><dd>{(w.versions.get(token) ?? 0) + 1}{doc?.as_of ? ` · as of ${doc.as_of}` : ''}</dd>
        <dt>Token</dt><dd className="mono" title={token}>#{token.slice(0, 8)}…</dd>
      </dl>
      {doc?.changes?.length ? <ul className="changes">{doc.changes.slice(0, 6).map((c: any, i: number) => <li key={i}>{typeof c === 'string' ? c : JSON.stringify(c)}</li>)}</ul> : null}
      <button className="link" onClick={() => setOpen(!open)}>{open ? 'Hide' : 'Show'} the document behind this pointer</button>
      {open && <pre className="doc">{doc ? JSON.stringify(doc, null, 1).slice(0, 4000) : 'This document is not in the local store.'}</pre>}
    </Section>
    {!w.isUnit(token) && <Section title="Who has a say">
      <div className="rows">{[...owners].sort((x, y) => y[1] - x[1]).map(([o, s]) => (
        <div key={o} className="row"><Who id={o} /><span className="meter"><i style={{ width: `${(100 * s) / (total || 1)}%` }} /></span><span className="num">{Math.round((100 * s) / (total || 1))} %</span></div>))}</div>
      <p className="note">Voting weight follows the shares of the units. The building token itself is held by <Who id={w.owner.get(building)} small />.</p>
    </Section>}
  </>
}

function Units({ building, token }: { building: string; token: string }) {
  const w = app.world
  const b = w.buildings.get(building)!
  return <div className="rows">{b.units.map((u) => { const x = w.units.get(u)!; return (
    <button key={u} className={'row unit' + (u === token ? ' on' : '')} onClick={() => select(u, 'units')}>
      <span className="mono">…{x.vbo.slice(-6)}</span><span className="muted">{x.area ?? x.share} m²</span><LabelChip unit={u} /><Who id={w.owner.get(u)} small />
      {w.statusOf(u) === 1 && <span className="chip" style={{ background: '#f5b942', color: '#1a1300' }}>escrow</span>}
    </button>) })}</div>
}

function Record({ token }: { token: string }) {
  const w = app.world
  const list = w.attestationsOf(token)
  if (!list.length) return <Empty>{w.isUnit(token) ? 'No attestations on this unit.' : 'No attestations on the building token itself. Energy labels sit on the units.'}</Empty>
  return <><div className="timeline">{list.map((a) => { const st = attState(a); const label = w.labels.get(a.dataHash); return (
    <div key={a.uid} className={'event ' + st.tone}>
      <div className="event-head"><b>{w.describeKind(a.kind)}</b>{a.kind === KIND.ENERGY_LABEL && label && <span className="chip label" style={{ background: LABEL_COLOUR[label.cls] }}>{label.cls}</span>}<span className={'state ' + st.tone}>{st.text}</span></div>
      <div className="event-body">
        {w.notes.get(a.dataHash) && <div>“{w.notes.get(a.dataHash)}”</div>}
        <div>Issued by <Who id={a.issuer} small />{a.time ? ` on ${fmtDate(a.time)}` : label ? ` · registered ${label.registered}` : ''}</div>
        <div>{a.validUntil ? `Valid until ${fmtDate(a.validUntil - 86400)}` : 'No end date'}{a.batch ? ' · issued in a batch and anchored' : ''}</div>
      </div>
    </div>) })}</div>
    <p className="note">Whether an attestation still counts is worked out when it is read, against the chain’s clock.</p></>
}

function Components({ token, building }: { token: string; building: string }) {
  const w = app.world
  const actor = useApp((s) => s.actor)
  const scopes = w.isUnit(token) ? [token] : [building, ...w.buildings.get(building)!.units]
  const groups = scopes.map((t) => [t, w.componentsIn(t)] as const).filter(([, c]) => c.length)
  const allowed = w.installers.filter((i) => scopes.includes(i.property) && i.until >= w.now && i.owner === w.owner.get(i.property))
  const loose = w.heldBy(app.chain.actor(actor).address)
  return <>
    {groups.length === 0 ? <Empty>No components recorded here yet. A surveyor can record what is already in the building, once the owner allows it.</Empty> :
      groups.map(([t, list]) => <Section key={t} title={w.isUnit(t) ? `In unit …${w.units.get(t)!.vbo.slice(-6)}` : 'Shared parts of the building'}>
        <div className="rows">{list.map((c) => <div key={c.id} className="row"><span className="mono">{c.uid}</span><span className="muted grow">{w.docs.get(cidFor(c.id))?.description ?? ''}</span>
          <button className="mini" onClick={() => openForm('comp.remove', { component: c.id })}>Take out</button></div>)}</div></Section>)}
    {allowed.length > 0 && <Section title="Installers the owner allowed"><div className="rows">{allowed.map((i, k) => <div key={k} className="row"><Who id={i.installer} /><span className="muted">{w.nameOf(i.property)}</span><span className="muted">until {fmtDate(i.until)}</span></div>)}</div></Section>}
    {loose.length > 0 && <Section title={`Loose components held by ${app.chain.actor(actor).name}`}><div className="rows">{loose.map((c) => <div key={c.id} className="row"><span className="mono">{c.uid}</span><span className="grow" />
      <button className="mini" onClick={() => openForm('comp.install', { component: c.id, property: token })}>Install here</button></div>)}</div></Section>}
  </>
}
const cidCache = new Map<string, string>()
function cidFor(component: string): string {
  if (!cidCache.has(component)) {
    cidCache.set(component, '')
    void app.chain.read<string>('components', 'tokenURI', [BigInt(component)]).then((uri) => cidCache.set(component, uri.replace('ipfs://', ''))).catch(() => {})
  }
  return cidCache.get(component) ?? ''
}

function Decisions({ building }: { building: string }) {
  const list = app.world.proposalsOf(building)
  if (!list.length) return <><Empty>No decisions have been put to the owners of this building.</Empty>
    <button className="mini" onClick={() => openForm('gov.propose', { building })}>Put a decision to the owners</button></>
  return <>{list.map((p) => <ProposalCard key={p.id} p={p} />)}</>
}
function ProposalCard({ p }: { p: Proposal }) {
  const w = app.world
  const approved = useRead(() => app.chain.read<boolean>('governance', 'isApproved', [BigInt(p.id)]), [p.id])
  const t = w.tally(p)
  const all = NAMES[p.action] === 'START_DECONSTRUCTION'
  const open = !p.executed && !p.overridden && p.deadline > w.now
  const byOwner = new Map<string, { share: number; vote: number }>()
  for (const u of t.voters) { const o = w.owner.get(u)!; const v = p.votes[u]?.vote ?? 0; const e = byOwner.get(o + v) ?? { share: 0, vote: v }; e.share += w.units.get(u)?.share ?? 1; byOwner.set(o + v, e) }
  return <div className="card">
    <div className="event-head"><b>#{p.id} {w.describeKind(p.action)}</b>
      <span className={'state ' + (p.executed ? 'dim' : approved ? 'good' : 'bad')}>{p.executed ? 'carried out' : approved ? (p.overridden ? 'approved by court ruling' : 'approved') : open ? 'not approved yet' : 'not approved'}</span></div>
    <div className="event-body">“{w.notes.get(p.payloadHash) ?? 'plan stored off-chain'}” · proposed by <Who id={p.proposer} small /> · voting until {fmtDate(p.deadline)}</div>
    <div className="tally"><i className="yes" style={{ width: `${(100 * t.consented) / t.total}%` }} /><i className="no" style={{ width: `${(100 * t.objected) / t.total}%` }} />{!all && <em style={{ left: '50%' }} />}</div>
    <p className="note">{Math.round((100 * t.consented) / t.total)} % consented, {Math.round((100 * t.objected) / t.total)} % objected. Needs {all ? 'every owner' : 'more than half of the shares'}.</p>
    <div className="rows">{[...byOwner].map(([k, e]) => <div key={k} className="row"><Who id={k.slice(0, 42)} small /><span className="num">{Math.round((100 * e.share) / t.total)} %</span>
      <span className={'state ' + (e.vote === 1 ? 'good' : e.vote === 2 ? 'bad' : 'dim')}>{['no vote yet', 'consents', 'objects'][e.vote]}</span></div>)}</div>
    {open && <div className="buttons"><button className="mini" onClick={() => openForm('gov.consent', { proposal: p.id })}>Consent</button><button className="mini" onClick={() => openForm('gov.object', { proposal: p.id })}>Object</button></div>}
  </div>
}

function SaleTab({ token }: { token: string }) {
  const w = app.world
  const status = w.statusOf(token)
  const buyer = w.escrowBuyer.get(token)
  const sales = w.salesOf(token)
  const open = sales.find((s) => s.state === 'open')
  return <>
    <div className="paths">
      <div className={'path' + (status === 1 && !open ? ' live' : '')}>
        <h5>Through the notary only</h5>
        <ol><li className={status === 1 ? 'done' : ''}>Notary opens an escrow naming the buyer</li><li>Seller transfers the token</li></ol>
        <p className="note">The money moves outside the system.</p>
        {status === 1 ? <p>Escrow open for <Who id={buyer} />. <button className="mini" onClick={() => openForm('sale.transfer', { property: token, to: buyer! })}>Transfer</button></p>
          : <button className="mini" onClick={() => openForm('sale.open', { property: token })}>Open escrow</button>}
      </div>
      <div className={'path' + (open ? ' live' : '')}>
        <h5>With payment on the same chain</h5>
        <ol><li className={open ? 'done' : ''}>Notary records the terms</li><li className={open?.accepted ? 'done' : ''}>Seller accepts</li>
          <li className={open && open.funded === open.price + open.fee ? 'done' : ''}>Buyer pays in</li><li>Notary settles: token, price and fee move together</li></ol>
        {open ? <OpenSale s={open} /> : <button className="mini" onClick={() => openForm('paid.open', { property: token })}>Open a sale with payment</button>}
      </div>
    </div>
    {status >= 2 && <p className="hint">This property is {STATUS[status].toLowerCase()}. It can no longer be sold.</p>}
    {sales.filter((s) => s.state !== 'open').length > 0 && <Section title="Earlier sales with payment"><div className="rows">{sales.filter((s) => s.state !== 'open').map((s) =>
      <div key={s.id} className="row"><span>#{s.id}</span><Who id={s.seller} small /><span>→</span><Who id={s.buyer} small /><span className="num">{fmtEur(s.price)}</span><span className={'state ' + (s.state === 'settled' ? 'good' : 'dim')}>{s.state}</span></div>)}</div></Section>}
  </>
}
function OpenSale({ s }: { s: Sale }) {
  const due = s.price + s.fee
  const balance = useRead(() => app.chain.read<bigint>('eur', 'balanceOf', [s.buyer]), [s.id])
  return <div className="sale">
    <dl className="kv"><dt>Sale</dt><dd>#{s.id}</dd><dt>Seller</dt><dd><Who id={s.seller} /> {s.accepted ? '· accepted' : '· has not accepted yet'}</dd><dt>Buyer</dt><dd><Who id={s.buyer} /> · holds {balance === undefined ? '…' : fmtEur(balance)}</dd>
      <dt>Price</dt><dd>{fmtEur(s.price)} + {fmtEur(s.fee)} duties and fees</dd><dt>Deadline</dt><dd>{fmtDate(s.deadline)}</dd></dl>
    <div className="tally"><i className="yes" style={{ width: `${Number((s.funded * 100n) / (due || 1n))}%` }} /></div>
    <p className="note">{fmtEur(s.funded)} of {fmtEur(due)} paid in.</p>
    <div className="buttons">
      <button className="mini" onClick={() => openForm('paid.accept', { sale: s.id })}>Accept</button><button className="mini" onClick={() => openForm('paid.deposit', { sale: s.id })}>Pay in</button>
      <button className="mini" onClick={() => openForm('paid.settle', { sale: s.id })}>Settle</button><button className="mini" onClick={() => openForm('paid.cancel', { sale: s.id })}>Cancel</button></div>
  </div>
}
