// Small shared pieces: formatting, colours, chips.
import { useEffect, useState, type ReactNode } from 'react'
import { app, useApp } from '../app/store.ts'
import { STATUS, type Attestation } from '../core/world.ts'

export const LABEL_COLOUR: Record<string, string> = {
  'A++++': '#00843d', 'A+++': '#008f3f', 'A++': '#009a44', 'A+': '#16a34a', A: '#2fb24c',
  B: '#7cc242', C: '#c8d400', D: '#ffe500', E: '#fbb900', F: '#ee7203', G: '#e2001a',
}
export const STATUS_COLOUR = ['#5b7fa6', '#f5b942', '#f07f3c', '#3b3f4a']
const ACTOR_COLOURS: Record<string, string> = {
  admin: '#8b93a7', oracle: '#4cc9f0', notary: '#f5b942', assessor: '#2fb24c', municipality: '#f07f3c', surveyor: '#b8a1ff',
  reclaimer: '#00c2a8', court: '#ff6b81', bank: '#ffd166', manufacturer: '#9ad1d4', owners_association: '#a78bfa',
  housing_association: '#60a5fa', owner_1: '#f472b6', owner_2: '#fb923c', owner_3: '#a3e635', owner_4: '#22d3ee',
  owner_5: '#e879f9', owner_6: '#facc15', owner_7: '#34d399', owner_8: '#f87171',
}
export const actorColour = (key: string) => ACTOR_COLOURS[key] ?? '#8b93a7'
export const hexToRgb = (hex: string): [number, number, number] =>
  [parseInt(hex.slice(1, 3), 16), parseInt(hex.slice(3, 5), 16), parseInt(hex.slice(5, 7), 16)]

export const fmtDate = (t?: number) => t ? new Date(t * 1000).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' }) : '—'
export const fmtEur = (cents: bigint | number) => '€ ' + (Number(cents) / 100).toLocaleString('en-GB', { maximumFractionDigits: 0 })
export const fmtGas = (gas?: string) => gas && gas !== '0' ? `${Number(gas).toLocaleString('en-GB')} gas` : ''
export const shortCid = (cid: string) => cid ? `${cid.slice(0, 10)}…${cid.slice(-6)}` : '—'

export function Who({ id, small }: { id?: string; small?: boolean }) {
  if (!id) return <span className="muted">—</span>
  const a = app.chain.byKey.get(id) ?? app.chain.byAddress.get(id.toLowerCase())
  if (!a) return <span className="who"><i style={{ background: '#555' }} />{app.chain.nameOf(id)}</span>
  return <span className={'who' + (small ? ' small' : '')} title={a.blurb}><i style={{ background: actorColour(a.key) }} />{a.name}</span>
}

export function LabelChip({ unit }: { unit: string }) {
  const l = app.world.labelOf(unit)
  if (!l) return <span className="chip ghost">no label</span>
  const cls = l.label?.cls ?? '?'
  if (l.att.revoked) return <span className="chip ghost" title="Withdrawn by its issuer">{cls} withdrawn</span>
  if (!l.valid) return <span className="chip ghost" title={`Expired on ${fmtDate(l.att.validUntil)}`}><s>{cls}</s> expired</span>
  return <span className="chip label" style={{ background: LABEL_COLOUR[cls] ?? '#777' }} title={`Valid until ${fmtDate(l.att.validUntil)}`}>{cls}</span>
}

export function StatusChip({ token }: { token: string }) {
  const s = app.world.statusOf(token)
  return <span className="chip" style={{ background: STATUS_COLOUR[s], color: s === 1 ? '#1a1300' : '#fff' }}>{STATUS[s]}</span>
}

export function attState(a: Attestation): { text: string; tone: 'good' | 'bad' | 'dim' } {
  const w = app.world
  if (a.revoked) return { text: 'withdrawn', tone: 'bad' }
  const current = w.current.get(`${a.token}:${a.kind}`) === a.uid
  if (a.validUntil !== 0 && a.validUntil <= w.now) return { text: current ? 'expired' : 'replaced, expired', tone: current ? 'bad' : 'dim' }
  return current ? { text: 'current', tone: 'good' } : { text: 'replaced', tone: 'dim' }
}

/** Reads something from the chain and reads it again whenever the chain moves. */
export function useRead<T>(read: () => Promise<T>, deps: unknown[]): T | undefined {
  const rev = useApp((s) => s.rev)
  const [value, setValue] = useState<T>()
  useEffect(() => {
    let live = true
    read().then((v) => { if (live) setValue(v) }).catch(() => { if (live) setValue(undefined) })
    return () => { live = false }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [rev, ...deps])
  return value
}

export function Section({ title, children, aside }: { title: string; children: ReactNode; aside?: ReactNode }) {
  return <section className="section"><header><h4>{title}</h4>{aside}</header>{children}</section>
}
export const Empty = ({ children }: { children: ReactNode }) => <p className="empty">{children}</p>
