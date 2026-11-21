// What the app knows: the static neighbourhood data, plus the state folded from the chain's events.
import { encodeAbiParameters, keccak256, parseEventLogs, sha256, toBytes, type Address, type Hex } from 'viem'
import { Chain, CONTRACTS, EVENTS_ABI, KIND, NAMES } from './chain.ts'

export type IndexEntry = {
  pand_id: string; token_id: string; year: number; cid_v1: string; cid_v2: string | null
  units: { vbo_id: string; token_id: string; use: string; area: number; cid: string }[]
}
export type Label = { cls: string; registered: string; recorded: string }
export type Building = { id: string; pand: string; year?: number; units: string[] }
export type Unit = { id: string; vbo: string; building: string; share: number; use?: string; area?: number }
export type Attestation = {
  uid: Hex; token: string; kind: Hex; issuer: Address; dataHash: Hex; validUntil: number
  supersedes: Hex; revoked: boolean; batch?: Hex; block: number; time?: number
}
export type Component = { id: string; uid: string; holder: Address; parent: string | null; offeredTo?: string }
export type Proposal = {
  id: string; building: string; action: Hex; proposer: Address; payloadHash: Hex; deadline: number; voterCount: number
  votes: Record<string, { vote: number; share: number; owner: Address }>; overridden: boolean; executed: boolean
}
export type Sale = {
  id: string; token: string; buyer: Address; seller: Address; notary: Address; price: bigint; fee: bigint
  deadline: number; funded: bigint; accepted: boolean; state: 'open' | 'settled' | 'cancelled'
}
export type Installer = { property: string; owner: Address; installer: Address; until: number }

export const STATUS = ['Active', 'In escrow', 'Deconstruction', 'Demolished'] as const
export const LABEL_CLASSES = ['A++++', 'A+++', 'A++', 'A+', 'A', 'B', 'C', 'D', 'E', 'F', 'G']

// ---------------------------------------------------------------- hashes shared with the Python scripts
export function labelHash(l: Label): Hex {
  return keccak256(encodeAbiParameters(
    [{ type: 'string' }, { type: 'uint32' }, { type: 'uint32' }], [l.cls, Number(l.registered), Number(l.recorded)]))
}
export const tokenIdOf = (prefix: 'pand' | 'vbo', bagId: string) => BigInt(keccak256(toBytes(`BAG:${prefix}:${bagId}`))).toString()
export const componentIdOf = (uid: string) => BigInt(keccak256(toBytes(uid))).toString()

function canonical(value: any): string {
  if (Array.isArray(value)) return '[' + value.map(canonical).join(',') + ']'
  if (value && typeof value === 'object') {
    return '{' + Object.keys(value).sort().map((k) => JSON.stringify(k) + ':' + canonical(value[k])).join(',') + '}'
  }
  return JSON.stringify(value)
}
const B32 = 'abcdefghijklmnopqrstuvwxyz234567'
/** CIDv1 (raw, sha2-256, base32) of the canonical JSON, as in analysis/replay/chain.py. */
export function cidOf(doc: unknown): string {
  const digest = toBytes(sha256(toBytes(canonical(doc))))
  const bytes = new Uint8Array([0x01, 0x55, 0x12, 0x20, ...digest])
  let bits = 0, value = 0, out = 'b'
  for (const b of bytes) {
    value = (value << 8) | b; bits += 8
    while (bits >= 5) { out += B32[(value >>> (bits - 5)) & 31]; bits -= 5 }
    value &= (1 << bits) - 1
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31]
  return out
}

export const yyyymmdd = (timestamp: number) => new Date(timestamp * 1000).toISOString().slice(0, 10).replace(/-/g, '')
export const dateOf = (timestamp: number) => new Date(timestamp * 1000).toISOString().slice(0, 10)

// ---------------------------------------------------------------- the world
export class World {
  buildings = new Map<string, Building>()
  units = new Map<string, Unit>()
  docs = new Map<string, any>()                   // by CID: stands in for IPFS
  labels = new Map<string, Label>()               // by dataHash
  notes = new Map<string, string>()               // by hash: the text behind a deed, permit or plan hash

  owner = new Map<string, Address>()
  status = new Map<string, number>()
  escrowBuyer = new Map<string, Address>()
  cid = new Map<string, string>()                 // known current metadata pointer, where an event told us
  versions = new Map<string, number>()            // metadata pointer moves per token
  attestations = new Map<Hex, Attestation>()
  current = new Map<string, Hex>()                // `${token}:${kind}` -> uid
  byToken = new Map<string, Hex[]>()
  batches = 0
  components = new Map<string, Component>()
  installers: Installer[] = []
  proposals = new Map<string, Proposal>()
  sales = new Map<string, Sale>()
  lastBlock = -1n
  now = 0                                         // time of the latest block
  revision = 0                                    // bumped on every change, for the UI

  constructor(index: IndexEntry[], passportsV1: any[], passportsV2: any[]) {
    this.index = index
    for (const [i, b] of index.entries()) {
      this.docs.set(b.cid_v1, passportsV1[i])
      if (b.cid_v2) this.docs.set(b.cid_v2, passportsV2[i])
      this.staticYear.set(b.token_id, b.year)
      for (const u of b.units) this.staticUnit.set(u.token_id, u)
      for (const doc of [passportsV1[i], passportsV2[i]]) {
        for (const u of doc.verblijfsobjecten) for (const l of u.labels) {
          const label = { cls: l.Energieklasse, registered: l.Registratiedatum, recorded: l.Opnamedatum }
          this.labels.set(labelHash(label), label)
        }
      }
    }
  }
  index: IndexEntry[]
  private staticYear = new Map<string, number>()
  private staticUnit = new Map<string, IndexEntry['units'][number]>()
  private base: any[] = []                         // decoded logs, kept so a reset can fold again

  /** Reads new events and folds them in. Returns true when something changed. */
  async sync(chain: Chain): Promise<boolean> {
    const head = await chain.pub.getBlock({ blockTag: 'latest' })
    const timeChanged = Number(head.timestamp) !== this.now
    this.now = Number(head.timestamp)
    if (head.number < this.lastBlock) this.rewind(head.number)
    if (head.number === this.lastBlock) { if (timeChanged) this.revision++; return timeChanged }
    const raw = await chain.pub.getLogs({
      address: Object.values(CONTRACTS).map((c) => c.address), fromBlock: this.lastBlock + 1n, toBlock: head.number,
    })
    const logs = parseEventLogs({ abi: EVENTS_ABI, logs: raw, strict: false })
    for (const log of logs) this.fold(log)
    this.base.push(...logs)
    this.lastBlock = head.number
    this.revision++
    return true
  }

  /** After a chain reset: forget everything after `block` and fold the remaining events again. */
  private rewind(block: bigint) {
    const keep = this.base.filter((l) => l.blockNumber <= block)
    for (const m of [this.buildings, this.units, this.owner, this.status, this.escrowBuyer, this.cid, this.versions,
      this.attestations, this.current, this.byToken, this.components, this.proposals, this.sales]) m.clear()
    this.installers = []; this.batches = 0; this.base = keep
    for (const log of keep) this.fold(log)
    this.lastBlock = block
  }

  private fold(log: any) {
    const a = log.args ?? {}
    const from = (log.address as string).toLowerCase()
    const s = (v: bigint) => v.toString()
    const time = log.blockTimestamp ? Number(log.blockTimestamp) : undefined
    switch (log.eventName) {
      case 'BuildingMinted':
        this.buildings.set(s(a.tokenId), { id: s(a.tokenId), pand: a.bagPandId, year: this.staticYear.get(s(a.tokenId)), units: [] })
        break
      case 'UnitMinted': {
        const st = this.staticUnit.get(s(a.tokenId))
        this.units.set(s(a.tokenId), { id: s(a.tokenId), vbo: a.bagVboId, building: s(a.buildingId), share: Number(a.share), use: st?.use, area: st?.area })
        this.buildings.get(s(a.buildingId))?.units.push(s(a.tokenId))
        break
      }
      case 'Transfer':
        if (from === CONTRACTS.registry.address.toLowerCase()) this.owner.set(s(a.tokenId), a.to)
        else if (from === CONTRACTS.components.address.toLowerCase()) {
          const c = this.components.get(s(a.tokenId))
          if (c) { c.holder = a.to; c.offeredTo = undefined }
        }
        break
      case 'StatusChanged': this.status.set(s(a.tokenId), Number(a.to)); break
      case 'EscrowOpened': this.escrowBuyer.set(s(a.tokenId), a.buyer); break
      case 'EscrowClosed': this.escrowBuyer.delete(s(a.tokenId)); break
      case 'MetadataUpdate':
        if (from === CONTRACTS.registry.address.toLowerCase()) this.versions.set(s(a._tokenId), (this.versions.get(s(a._tokenId)) ?? 0) + 1)
        break
      case 'Attested': {
        const token = s(a.tokenId)
        this.attestations.set(a.uid, {
          uid: a.uid, token, kind: a.kind, issuer: a.issuer, dataHash: a.dataHash, validUntil: Number(a.validUntil),
          supersedes: a.supersedes, revoked: false, block: Number(log.blockNumber), time,
        })
        this.current.set(`${token}:${a.kind}`, a.uid)
        this.byToken.set(token, [...(this.byToken.get(token) ?? []), a.uid])
        if (a.newCid) this.cid.set(token, a.newCid)
        break
      }
      case 'AnchoredFromBatch': { const x = this.attestations.get(a.uid); if (x) x.batch = a.batchId; break }
      case 'Revoked': { const x = this.attestations.get(a.uid); if (x) x.revoked = true; break }
      case 'BatchAttested': this.batches++; break
      case 'BatchRevoked':
        for (const x of this.attestations.values()) if (x.batch === a.batchId) x.revoked = true
        break
      case 'ComponentMinted':
        this.components.set(s(a.tokenId), { id: s(a.tokenId), uid: a.uid, holder: a.to, parent: null })
        break
      case 'ComponentOffered': { const c = this.components.get(s(a.componentId)); if (c) c.offeredTo = s(a.propertyId); break }
      case 'Attached': { const c = this.components.get(s(a.componentId)); if (c) { c.parent = s(a.propertyId); c.offeredTo = undefined } break }
      case 'Detached': { const c = this.components.get(s(a.componentId)); if (c) { c.parent = null; c.holder = a.to } break }
      case 'InstallerApproved':
        this.installers = this.installers.filter((i) => !(i.property === s(a.propertyId) && i.owner === a.owner && i.installer === a.installer))
        this.installers.push({ property: s(a.propertyId), owner: a.owner, installer: a.installer, until: Number(a.until) })
        break
      case 'Proposed':
        this.proposals.set(s(a.proposalId), {
          id: s(a.proposalId), building: s(a.buildingId), action: a.action, proposer: a.proposer, payloadHash: a.payloadHash,
          deadline: Number(a.deadline), voterCount: Number(a.voterCount), votes: {}, overridden: false, executed: false,
        })
        break
      case 'Voted': {
        const p = this.proposals.get(s(a.proposalId))
        if (p) p.votes[s(a.unitId)] = { vote: Number(a.vote), share: Number(a.share), owner: a.owner }
        break
      }
      case 'Overridden': { const p = this.proposals.get(s(a.proposalId)); if (p) p.overridden = true; break }
      case 'Executed': { const p = this.proposals.get(s(a.proposalId)); if (p) p.executed = true; break }
      case 'SaleOpened':
        this.sales.set(s(a.saleId), {
          id: s(a.saleId), token: s(a.tokenId), buyer: a.buyer, seller: a.seller, notary: a.notary, price: a.price,
          fee: a.fee, deadline: Number(a.deadline), funded: 0n, accepted: false, state: 'open',
        })
        break
      case 'SaleAccepted': { const x = this.sales.get(s(a.saleId)); if (x) x.accepted = true; break }
      case 'Deposited': { const x = this.sales.get(s(a.saleId)); if (x) x.funded = a.funded; break }
      case 'SaleSettled': { const x = this.sales.get(s(a.saleId)); if (x) x.state = 'settled'; break }
      case 'SaleCancelled': { const x = this.sales.get(s(a.saleId)); if (x) x.state = 'cancelled'; break }
      case 'Refunded': { const x = this.sales.get(s(a.saleId)); if (x) x.funded -= a.amount; break }
    }
  }

  // ---------------------------------------------------------------- questions the UI and the scripts ask
  buildingOf(token: string): string { return this.units.get(token)?.building ?? token }
  isUnit(token: string) { return this.units.has(token) }

  /** Effective status: a unit follows its building once that is under deconstruction or demolished. */
  statusOf(token: string): number {
    const own = this.status.get(token) ?? 0
    const u = this.units.get(token)
    if (u && own !== 3) { const b = this.status.get(u.building) ?? 0; if (b >= 2) return b }
    return own
  }

  nameOf(token: string): string {
    const u = this.units.get(token)
    if (u) return `unit ${u.vbo.slice(-6)}`
    const b = this.buildings.get(token)
    if (b) return `building ${b.pand.slice(-6)}`
    const c = this.components.get(token)
    return c ? c.uid : `#${token.slice(0, 6)}…`
  }

  currentAttestation(token: string, kind: Hex): Attestation | undefined {
    const uid = this.current.get(`${token}:${kind}`)
    return uid ? this.attestations.get(uid) : undefined
  }
  isValid(a: Attestation | undefined): boolean {
    return !!a && !a.revoked && (a.validUntil === 0 || a.validUntil > this.now)
  }
  /** Current energy label of a unit: its class, and whether it still counts today. */
  labelOf(unit: string): { label?: Label; att: Attestation; valid: boolean } | undefined {
    const att = this.currentAttestation(unit, KIND.ENERGY_LABEL)
    return att ? { label: this.labels.get(att.dataHash), att, valid: this.isValid(att) } : undefined
  }
  attestationsOf(token: string): Attestation[] {
    return (this.byToken.get(token) ?? []).map((u) => this.attestations.get(u)!).reverse()
  }
  componentsIn(property: string): Component[] {
    return [...this.components.values()].filter((c) => c.parent === property)
  }
  heldBy(address: string): Component[] {
    return [...this.components.values()].filter((c) => !c.parent && c.holder.toLowerCase() === address.toLowerCase())
  }
  ownedBy(address: string): string[] {
    const a = address.toLowerCase()
    return [...this.owner].filter(([, o]) => o.toLowerCase() === a).map(([t]) => t)
  }
  proposalsOf(building: string): Proposal[] {
    return [...this.proposals.values()].filter((p) => p.building === building).reverse()
  }
  salesOf(token: string): Sale[] { return [...this.sales.values()].filter((x) => x.token === token).reverse() }
  openSaleOf(token: string): Sale | undefined { return this.salesOf(token).find((x) => x.state === 'open') }
  canInstall(property: string, who: string): boolean {
    const owner = this.owner.get(property)
    if (!owner) return false
    if (owner.toLowerCase() === who.toLowerCase()) return true
    return this.installers.some((i) => i.property === property && i.owner === owner
      && i.installer.toLowerCase() === who.toLowerCase() && i.until >= this.now)
  }
  /** Shares consented on a proposal, of the total at the time it was made. */
  tally(p: Proposal): { consented: number; objected: number; total: number; voters: string[] } {
    const b = this.buildings.get(p.building)
    const voters = b && b.units.length ? b.units : [p.building]
    let consented = 0, objected = 0
    for (const v of Object.values(p.votes)) { if (v.vote === 1) consented += v.share; if (v.vote === 2) objected += v.share }
    const total = voters.reduce((n, u) => n + (this.units.get(u)?.share ?? 1), 0)
    return { consented, objected, total, voters }
  }
  unitDoc(unit: string): any {
    const u = this.units.get(unit)
    if (!u) return {}
    return { pand_id: this.buildings.get(u.building)?.pand, vbo_id: u.vbo, gebruiksdoel: u.use ?? 'woonfunctie', oppervlakte: u.area ?? u.share }
  }
  describeKind(kind: Hex) { return (NAMES[kind] ?? kind.slice(0, 10)).replace(/_/g, ' ').toLowerCase() }
}
