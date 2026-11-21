// The action catalogue: everything a role can do, defined once. A button in the app and a step in a role's
// script both end up in perform(), so hands-on play, scripted roles and later simulations share one path
// and write the same record.
import { keccak256, parseEventLogs, toBytes, type Address, type Hex } from 'viem'
import { ACTION, Chain, CONTRACTS, EVENTS_ABI, KIND, Rejected, type Actor, type Call, type RoleKind } from './chain.ts'
import type { Backend, Entry, Source } from './session.ts'
import { cidOf, dateOf, labelHash, tokenIdOf, yyyymmdd, World } from './world.ts'

export type Ctx = { chain: Chain; world: World; backend: Backend }

export type ParamType = 'property' | 'building' | 'unit' | 'actor' | 'component' | 'proposal' | 'sale' | 'eur'
  | 'text' | 'days' | 'class' | 'decision' | 'number' | 'bagid'
export type Param = { name: string; label: string; type: ParamType; optional?: boolean; hint?: string; initial?: string }
export type Params = Record<string, string>

export type ActionDef = {
  id: string
  title: string
  group: 'Sale' | 'Paid sale' | 'Record' | 'Components' | 'Decisions' | 'Lifecycle' | 'Registry'
  roles: RoleKind[]            // who normally does this; anyone may try, and the contracts decide
  checks: string               // what the contracts check, in one line
  params: Param[]
  plan(cx: Ctx, from: Address, p: Params): Promise<Call[]>
}

const hash = (text: string): Hex => keccak256(toBytes(text))
const cents = (euros: string) => BigInt(Math.round(Number(euros) * 100))
const DAY = 86400
const DECISIONS: Record<string, Hex> = {
  shared_parts: ACTION.SHARED_PARTS, deconstruction: ACTION.START_DECONSTRUCTION, renovation: ACTION.RENOVATE_OCCUPIED,
}

/** Keeps the text behind a hash, so that the record and the screens can show what was signed. */
async function note(cx: Ctx, text: string): Promise<Hex> {
  const h = hash(text)
  cx.world.notes.set(h, text)
  await cx.backend.append({ type: 'store', kind: 'note', key: h, value: text })
  return h
}
async function putDoc(cx: Ctx, doc: unknown): Promise<string> {
  const cid = cidOf(doc)
  cx.world.docs.set(cid, doc)
  await cx.backend.append({ type: 'store', kind: 'doc', key: cid, value: doc })
  return cid
}
function need(p: Params, ...names: string[]) {
  for (const n of names) if (!p[n]) throw new Error(`“${n}” is missing`)
}
async function currentCid(cx: Ctx, token: string): Promise<string> {
  return (await cx.chain.read<{ cid: string }>('registry', 'propertyOf', [BigInt(token)])).cid
}
function saleOf(cx: Ctx, p: Params) {
  need(p, 'sale')
  const sale = cx.world.sales.get(p.sale)
  if (!sale) throw new Error(`there is no sale ${p.sale}`)
  return sale
}

function vote(kind: 'consent' | 'object') {
  return async (cx: Ctx, from: Address, p: Params): Promise<Call[]> => {
    need(p, 'proposal')
    const prop = cx.world.proposals.get(p.proposal)
    if (!prop) throw new Error(`there is no proposal ${p.proposal}`)
    const voters = cx.world.tally(prop).voters
    const mine = voters.filter((u) => cx.world.owner.get(u)?.toLowerCase() === from.toLowerCase())
    // without a unit of their own the call is still made, so that the contract gives its reason
    const units = p.unit ? [p.unit] : mine.length ? mine : voters.slice(0, 1)
    return units.map((u) => ({ contract: 'governance', fn: kind, args: [BigInt(p.proposal), BigInt(u)] }))
  }
}

export const ACTIONS: ActionDef[] = [
  // ------------------------------------------------------------------ sale, notary-gated
  {
    id: 'sale.open', title: 'Open escrow for a sale', group: 'Sale', roles: ['notary'],
    checks: 'Only a notary. The property must be active. Names the one buyer the token may go to.',
    params: [{ name: 'property', label: 'Property', type: 'property' }, { name: 'buyer', label: 'Buyer', type: 'actor' },
             { name: 'deed', label: 'Deed reference', type: 'text', initial: 'Deed of transfer' }],
    async plan(cx, _from, p) {
      need(p, 'property', 'buyer')
      return [{ contract: 'registry', fn: 'openEscrow', args: [BigInt(p.property), p.buyer, await note(cx, p.deed || 'deed')] }]
    },
  },
  {
    id: 'sale.transfer', title: 'Transfer the property', group: 'Sale', roles: ['owner'],
    checks: 'Only the owner, and only to the buyer named in an open escrow.',
    params: [{ name: 'property', label: 'Property', type: 'property' }, { name: 'to', label: 'To', type: 'actor' }],
    async plan(cx, _from, p) {
      need(p, 'property', 'to')
      const owner = cx.world.owner.get(p.property)
      return [{ contract: 'registry', fn: 'transferFrom', args: [owner, p.to, BigInt(p.property)] }]
    },
  },
  {
    id: 'sale.cancel', title: 'Cancel the escrow', group: 'Sale', roles: ['notary'],
    checks: 'Only a notary. The property returns to active.',
    params: [{ name: 'property', label: 'Property', type: 'property' }],
    async plan(_cx, _from, p) {
      need(p, 'property')
      return [{ contract: 'registry', fn: 'cancelEscrow', args: [BigInt(p.property)] }]
    },
  },
  // ------------------------------------------------------------------ sale with payment
  {
    id: 'paid.open', title: 'Open a sale with payment', group: 'Paid sale', roles: ['notary'],
    checks: 'Only a notary. Fixes buyer, price, fee and deadline. Nothing moves yet.',
    params: [{ name: 'property', label: 'Property', type: 'property' }, { name: 'buyer', label: 'Buyer', type: 'actor' },
             { name: 'price', label: 'Price (€)', type: 'eur', initial: '350000' }, { name: 'fee', label: 'Duties and fees (€)', type: 'eur', initial: '7000' },
             { name: 'days', label: 'Deadline in days', type: 'days', initial: '90' },
             { name: 'agreement', label: 'Sales agreement reference', type: 'text', initial: 'Private sales agreement' }],
    async plan(cx, _from, p) {
      need(p, 'property', 'buyer', 'price')
      const deadline = BigInt(cx.world.now + Number(p.days || 90) * DAY)
      return [{ contract: 'escrow', fn: 'openSale', args: [BigInt(p.property), p.buyer, CONTRACTS.eur.address, cents(p.price),
        cents(p.fee || '0'), await note(cx, p.agreement || 'agreement'), deadline] }]
    },
  },
  {
    id: 'paid.accept', title: 'Accept the sale (seller)', group: 'Paid sale', roles: ['owner'],
    checks: 'Only the seller. Lets the escrow move the token at settlement, not before.',
    params: [{ name: 'sale', label: 'Sale', type: 'sale' }],
    async plan(cx, from, p) {
      const sale = saleOf(cx, p)
      const calls: Call[] = []
      if (cx.world.owner.get(sale.token)?.toLowerCase() === from.toLowerCase()) {
        calls.push({ contract: 'registry', fn: 'approve', args: [CONTRACTS.escrow.address, BigInt(sale.token)], note: 'allow the escrow to move the token' })
      }
      calls.push({ contract: 'escrow', fn: 'acceptSale', args: [BigInt(p.sale)] })
      return calls
    },
  },
  {
    id: 'paid.deposit', title: 'Pay in the price (buyer)', group: 'Paid sale', roles: ['owner'],
    checks: 'Held by the escrow until settlement. Refundable once the sale is cancelled.',
    params: [{ name: 'sale', label: 'Sale', type: 'sale' }, { name: 'amount', label: 'Amount (€), empty = all that is due', type: 'eur', optional: true }],
    async plan(cx, _from, p) {
      const sale = saleOf(cx, p)
      const amount = p.amount ? cents(p.amount) : sale.price + sale.fee - sale.funded
      return [
        { contract: 'eur', fn: 'approve', args: [CONTRACTS.escrow.address, amount], note: 'authorise the payment' },
        { contract: 'escrow', fn: 'deposit', args: [BigInt(p.sale), amount] },
      ]
    },
  },
  {
    id: 'paid.settle', title: 'Settle the sale', group: 'Paid sale', roles: ['notary'],
    checks: 'Only the notary of this sale, only when fully paid and accepted. Token, price and fee move in one transaction.',
    params: [{ name: 'sale', label: 'Sale', type: 'sale' }, { name: 'deed', label: 'Deed reference', type: 'text', initial: 'Deed of transfer' }],
    async plan(cx, _from, p) {
      need(p, 'sale')
      return [{ contract: 'escrow', fn: 'settle', args: [BigInt(p.sale), await note(cx, p.deed || 'deed')] }]
    },
  },
  {
    id: 'paid.cancel', title: 'Cancel the sale', group: 'Paid sale', roles: ['notary', 'owner'],
    checks: 'The notary of this sale at any time; anyone once the deadline has passed. Money paid in can then be refunded.',
    params: [{ name: 'sale', label: 'Sale', type: 'sale' }],
    async plan(_cx, _from, p) { need(p, 'sale'); return [{ contract: 'escrow', fn: 'cancel', args: [BigInt(p.sale)] }] },
  },
  {
    id: 'paid.refund', title: 'Take back the money paid in', group: 'Paid sale', roles: ['owner'],
    checks: 'Only after the sale was cancelled, and only what this account paid in.',
    params: [{ name: 'sale', label: 'Sale', type: 'sale' }],
    async plan(_cx, _from, p) { need(p, 'sale'); return [{ contract: 'escrow', fn: 'refund', args: [BigInt(p.sale)] }] },
  },
  {
    id: 'money.issue', title: 'Issue payment tokens', group: 'Paid sale', roles: ['bank'],
    checks: 'Only the bank. Stands for a buyer’s euros or mortgage being made available.',
    params: [{ name: 'to', label: 'To', type: 'actor' }, { name: 'amount', label: 'Amount (€)', type: 'eur', initial: '357000' }],
    async plan(_cx, _from, p) { need(p, 'to', 'amount'); return [{ contract: 'eur', fn: 'mint', args: [p.to, cents(p.amount)] }] },
  },
  // ------------------------------------------------------------------ the record
  {
    id: 'label.issue', title: 'Issue an energy label', group: 'Record', roles: ['assessor'],
    checks: 'Only an assessor. Replaces the current label and moves the unit’s record to a new version.',
    params: [{ name: 'unit', label: 'Unit', type: 'unit' }, { name: 'class', label: 'Class', type: 'class', initial: 'A' },
             { name: 'years', label: 'Valid for (years)', type: 'number', initial: '10' }],
    async plan(cx, _from, p) {
      need(p, 'unit', 'class')
      const today = yyyymmdd(cx.world.now)
      const label = { cls: p.class, registered: today, recorded: today }
      const dataHash = labelHash(label)
      cx.world.labels.set(dataHash, label)
      await cx.backend.append({ type: 'store', kind: 'label', key: dataHash, value: label })
      const until = new Date(cx.world.now * 1000)
      until.setUTCFullYear(until.getUTCFullYear() + Number(p.years || 10)); until.setUTCHours(0, 0, 0, 0)
      const validUntil = Math.floor(until.getTime() / 1000) + DAY
      const expected = await currentCid(cx, p.unit)
      const doc = { ...(cx.world.docs.get(expected) ?? cx.world.unitDoc(p.unit)),
        energy_label: { Energieklasse: p.class, Registratiedatum: today, Opnamedatum: today, valid_until: yyyymmdd(validUntil - DAY) } }
      return [{ contract: 'hub', fn: 'attest', args: [BigInt(p.unit), KIND.ENERGY_LABEL, dataHash, BigInt(validUntil), await putDoc(cx, doc), expected] }]
    },
  },
  {
    id: 'label.withdraw', title: 'Withdraw the current energy label', group: 'Record', roles: ['assessor'],
    checks: 'Only its issuer. The earlier label does not come back.',
    params: [{ name: 'unit', label: 'Unit', type: 'unit' }],
    async plan(cx, _from, p) {
      need(p, 'unit')
      const att = cx.world.currentAttestation(p.unit, KIND.ENERGY_LABEL)
      if (!att) throw new Error('this unit has no energy label')
      return [{ contract: 'hub', fn: 'revoke', args: [att.uid] }]
    },
  },
  {
    id: 'permit.demolition', title: 'Issue a demolition permit', group: 'Record', roles: ['municipality'],
    checks: 'Only the municipality. Deconstruction cannot start without it.',
    params: [{ name: 'building', label: 'Building', type: 'building' }, { name: 'reference', label: 'Permit reference', type: 'text', initial: 'Demolition permit 2026-123' }],
    async plan(cx, _from, p) {
      need(p, 'building')
      return [{ contract: 'hub', fn: 'attest', args: [BigInt(p.building), KIND.DEMOLITION_PERMIT, await note(cx, p.reference || 'permit'), 0n, '', ''] }]
    },
  },
  {
    id: 'permit.building', title: 'Issue a building permit', group: 'Record', roles: ['municipality'],
    checks: 'Only the municipality.',
    params: [{ name: 'property', label: 'Property', type: 'property' }, { name: 'reference', label: 'Permit reference', type: 'text', initial: 'Building permit 2026-456' }],
    async plan(cx, _from, p) {
      need(p, 'property')
      return [{ contract: 'hub', fn: 'attest', args: [BigInt(p.property), KIND.PERMIT, await note(cx, p.reference || 'permit'), 0n, '', ''] }]
    },
  },
  {
    id: 'inspection.record', title: 'Record an inspection', group: 'Record', roles: ['reclaimer'],
    checks: 'Only a recognised reclaim company.',
    params: [{ name: 'property', label: 'Property', type: 'property' }, { name: 'report', label: 'Report', type: 'text', initial: 'Pre-demolition audit' }],
    async plan(cx, _from, p) {
      need(p, 'property')
      return [{ contract: 'hub', fn: 'attest', args: [BigInt(p.property), KIND.INSPECTION, await note(cx, p.report || 'report'), 0n, '', ''] }]
    },
  },
  // ------------------------------------------------------------------ components
  {
    id: 'comp.allow', title: 'Allow an installer', group: 'Components', roles: ['owner'],
    checks: 'Only the owner of the property. Lapses when the property is sold.',
    params: [{ name: 'property', label: 'Property', type: 'property' }, { name: 'installer', label: 'Installer', type: 'actor' },
             { name: 'days', label: 'For (days)', type: 'days', initial: '30' }],
    async plan(cx, _from, p) {
      need(p, 'property', 'installer')
      return [{ contract: 'composition', fn: 'approveInstaller', args: [BigInt(p.property), p.installer, BigInt(cx.world.now + Number(p.days || 30) * DAY)] }]
    },
  },
  {
    id: 'comp.record', title: 'Record an existing component', group: 'Components', roles: ['surveyor'],
    checks: 'Only a surveyor whom the owner allowed. The component is created already installed.',
    params: [{ name: 'property', label: 'Property', type: 'property' }, { name: 'uid', label: 'Component identifier', type: 'text', initial: 'window-W01' },
             { name: 'description', label: 'Description', type: 'text', initial: 'Timber window, double glazing, 2012' }],
    async plan(cx, _from, p) {
      need(p, 'property', 'uid')
      const cid = await putDoc(cx, { uid: p.uid, description: p.description ?? '', recorded_on: dateOf(cx.world.now) })
      return [{ contract: 'composition', fn: 'mintInstalled', args: [BigInt(p.property), p.uid, cid] }]
    },
  },
  {
    id: 'comp.mint', title: 'Create a token for a new component', group: 'Components', roles: ['manufacturer'],
    checks: 'Only a manufacturer. The first to use an identifier gets it.',
    params: [{ name: 'to', label: 'Holder', type: 'actor' }, { name: 'uid', label: 'Component identifier', type: 'text', initial: 'heat-pump-HP01' },
             { name: 'description', label: 'Description', type: 'text', initial: 'Air-source heat pump, 8 kW' }],
    async plan(cx, _from, p) {
      need(p, 'to', 'uid')
      const cid = await putDoc(cx, { uid: p.uid, description: p.description ?? '', made_on: dateOf(cx.world.now) })
      return [{ contract: 'components', fn: 'mint', args: [p.to, p.uid, cid] }]
    },
  },
  {
    id: 'comp.offer', title: 'Offer a component to a property', group: 'Components', roles: ['reclaimer', 'manufacturer', 'owner'],
    checks: 'Only the holder. Needed when somebody else carries out the installation.',
    params: [{ name: 'component', label: 'Component', type: 'component' }, { name: 'property', label: 'Property', type: 'property' }],
    async plan(_cx, _from, p) {
      need(p, 'component', 'property')
      return [{ contract: 'composition', fn: 'offerComponent', args: [BigInt(p.component), BigInt(p.property)] }]
    },
  },
  {
    id: 'comp.install', title: 'Install a component', group: 'Components', roles: ['reclaimer', 'manufacturer', 'owner'],
    checks: 'The owner or an allowed installer, and the holder must agree to this property. The property must be active.',
    params: [{ name: 'component', label: 'Component', type: 'component' }, { name: 'property', label: 'Property', type: 'property' }],
    async plan(cx, from, p) {
      need(p, 'component', 'property')
      const calls: Call[] = []
      if (cx.world.components.get(p.component)?.holder.toLowerCase() === from.toLowerCase()) {
        calls.push({ contract: 'components', fn: 'approve', args: [CONTRACTS.composition.address, BigInt(p.component)], note: 'hand the component over for installation' })
      }
      calls.push({ contract: 'composition', fn: 'attach', args: [BigInt(p.component), BigInt(p.property)] })
      return calls
    },
  },
  {
    id: 'comp.remove', title: 'Take a component out', group: 'Components', roles: ['owner'],
    checks: 'Only the owner of the property it is in. Allowed while active or under deconstruction.',
    params: [{ name: 'component', label: 'Component', type: 'component' }, { name: 'to', label: 'Hand over to', type: 'actor' }],
    async plan(_cx, _from, p) {
      need(p, 'component', 'to')
      return [{ contract: 'composition', fn: 'detach', args: [BigInt(p.component), p.to] }]
    },
  },
  {
    id: 'comp.transfer', title: 'Hand a loose component to someone', group: 'Components', roles: ['reclaimer', 'manufacturer', 'owner'],
    checks: 'Only the holder. Installed components cannot be moved this way.',
    params: [{ name: 'component', label: 'Component', type: 'component' }, { name: 'to', label: 'To', type: 'actor' }],
    async plan(cx, from, p) {
      need(p, 'component', 'to')
      const holder = cx.world.components.get(p.component)?.holder ?? from
      return [{ contract: 'components', fn: 'transferFrom', args: [holder, p.to, BigInt(p.component)] }]
    },
  },
  // ------------------------------------------------------------------ decisions
  {
    id: 'gov.propose', title: 'Put a decision to the owners', group: 'Decisions', roles: ['owner'],
    checks: 'Only an owner of the building or of one of its units. Voting weights are fixed at this moment.',
    params: [{ name: 'building', label: 'Building', type: 'building' }, { name: 'decision', label: 'Kind of decision', type: 'decision', initial: 'shared_parts' },
             { name: 'plan', label: 'What is proposed', type: 'text', initial: 'Solar panels on the shared roof' },
             { name: 'days', label: 'Voting period (days)', type: 'days', initial: '30' }],
    async plan(cx, _from, p) {
      need(p, 'building', 'decision')
      const action = DECISIONS[p.decision]
      if (!action) throw new Error(`unknown kind of decision “${p.decision}”`)
      const units = (cx.world.buildings.get(p.building)?.units ?? []).map(BigInt)
      return [{ contract: 'governance', fn: 'propose', args: [BigInt(p.building), action, await note(cx, p.plan || 'plan'), units, BigInt(Number(p.days || 30) * DAY)] }]
    },
  },
  {
    id: 'gov.consent', title: 'Consent', group: 'Decisions', roles: ['owner'],
    checks: 'Only the present owner of a unit, with that unit’s weight. Without a unit named: all units of this owner.',
    params: [{ name: 'proposal', label: 'Proposal', type: 'proposal' }, { name: 'unit', label: 'Unit (empty = all mine)', type: 'unit', optional: true }],
    plan: vote('consent'),
  },
  {
    id: 'gov.object', title: 'Object', group: 'Decisions', roles: ['owner'],
    checks: 'Only the present owner of a unit. Without a unit named: all units of this owner.',
    params: [{ name: 'proposal', label: 'Proposal', type: 'proposal' }, { name: 'unit', label: 'Unit (empty = all mine)', type: 'unit', optional: true }],
    plan: vote('object'),
  },
  {
    id: 'gov.override', title: 'Override a refusal by court ruling', group: 'Decisions', roles: ['court'],
    checks: 'Only a legal authority, and only for decisions whose rule allows an override.',
    params: [{ name: 'proposal', label: 'Proposal', type: 'proposal' }, { name: 'ruling', label: 'Ruling reference', type: 'text', initial: 'Court ruling C/13/2026/789' }],
    async plan(cx, _from, p) {
      need(p, 'proposal')
      return [{ contract: 'governance', fn: 'overrideApprove', args: [BigInt(p.proposal), await note(cx, p.ruling || 'ruling')] }]
    },
  },
  // ------------------------------------------------------------------ lifecycle
  {
    id: 'life.deconstruct', title: 'Start deconstruction', group: 'Lifecycle', roles: ['owner'],
    checks: 'The building owner or the proposer, with an approved decision and a valid demolition permit. Sales stop.',
    params: [{ name: 'building', label: 'Building', type: 'building' }, { name: 'proposal', label: 'Approved proposal', type: 'proposal' }],
    async plan(_cx, _from, p) {
      need(p, 'building', 'proposal')
      return [{ contract: 'registry', fn: 'startDeconstruction', args: [BigInt(p.building), BigInt(p.proposal)] }]
    },
  },
  {
    id: 'life.demolish', title: 'Confirm demolition', group: 'Lifecycle', roles: ['oracle'],
    checks: 'Only the registry. Every component must have left the building. Tokens are kept as history.',
    params: [{ name: 'building', label: 'Building', type: 'building' }],
    async plan(cx, _from, p) {
      need(p, 'building')
      const units = (cx.world.buildings.get(p.building)?.units ?? []).map(BigInt).sort((a, b) => (a < b ? -1 : 1))
      const expected = await currentCid(cx, p.building)
      const doc = { ...(cx.world.docs.get(expected) ?? {}), status: 'Pand gesloopt', demolished_on: dateOf(cx.world.now) }
      return [{ contract: 'registry', fn: 'demolish', args: [BigInt(p.building), units, await putDoc(cx, doc), expected] }]
    },
  },
  // ------------------------------------------------------------------ registry
  {
    id: 'registry.building', title: 'Register a building', group: 'Registry', roles: ['oracle'],
    checks: 'Only the registry. One token per BAG building identifier.',
    params: [{ name: 'pand', label: 'BAG building identifier', type: 'bagid', initial: '0363100099000001' }, { name: 'owner', label: 'Owner', type: 'actor' }],
    async plan(cx, _from, p) {
      need(p, 'pand', 'owner')
      const cid = await putDoc(cx, { pand_id: p.pand, status: 'Pand in gebruik', verblijfsobjecten: [], version: 1 })
      return [{ contract: 'registry', fn: 'mintBuilding', args: [p.owner, p.pand, cid] }]
    },
  },
  {
    id: 'registry.unit', title: 'Register a unit (division)', group: 'Registry', roles: ['oracle'],
    checks: 'Only the registry. The share must be above zero; it becomes the unit’s voting weight.',
    params: [{ name: 'building', label: 'Building', type: 'building' }, { name: 'vbo', label: 'BAG unit identifier', type: 'bagid', initial: '0363010099000001' },
             { name: 'share', label: 'Share', type: 'number', initial: '50' }, { name: 'owner', label: 'Owner', type: 'actor' }],
    async plan(cx, _from, p) {
      need(p, 'building', 'vbo', 'owner')
      const pand = cx.world.buildings.get(p.building)?.pand
      const cid = await putDoc(cx, { pand_id: pand, vbo_id: p.vbo, gebruiksdoel: 'woonfunctie', oppervlakte: Number(p.share) })
      return [{ contract: 'registry', fn: 'mintUnit', args: [p.owner, p.vbo, BigInt(p.building), Number(p.share ?? 0), cid] }]
    },
  },
]
export const ACTION_BY_ID = new Map(ACTIONS.map((a) => [a.id, a]))
export { tokenIdOf }

// ---------------------------------------------------------------- the one path every action takes
export type Meta = { source: Source; scenario?: string; step?: string }

export async function perform(cx: Ctx, actor: Actor, actionId: string, params: Params, meta: Meta): Promise<Entry> {
  const def = ACTION_BY_ID.get(actionId)
  const started = Date.now()
  const entry: Entry = { type: 'action', actor: actor.key, action: actionId, params, ...meta, txs: [], outputs: {} }
  let gas = 0n
  try {
    if (!def) throw new Error(`unknown action ${actionId}`)
    const calls = await def.plan(cx, actor.address, params)
    for (const call of calls) {
      const sent = await cx.chain.send(actor.address, call)
      gas += sent.gas
      entry.txs!.push({ hash: sent.hash, gas: sent.gas.toString(), fn: `${call.contract}.${call.fn}` })
      for (const log of parseEventLogs({ abi: EVENTS_ABI, logs: sent.logs, strict: false }) as any[]) {
        const a = log.args ?? {}
        if (log.eventName === 'Proposed') entry.outputs!.proposal = a.proposalId.toString()
        if (log.eventName === 'SaleOpened') entry.outputs!.sale = a.saleId.toString()
        if (log.eventName === 'ComponentMinted') entry.outputs!.component = a.tokenId.toString()
        if (log.eventName === 'Attested') entry.outputs!.attestation = a.uid
        if (log.eventName === 'BuildingMinted') entry.outputs!.building = a.tokenId.toString()
        if (log.eventName === 'UnitMinted') entry.outputs!.unit = a.tokenId.toString()
      }
    }
    entry.ok = true
  } catch (e) {
    entry.ok = false
    if (e instanceof Rejected) entry.rejection = e.rejection
    else entry.error = e instanceof Error ? e.message : String(e)
  }
  entry.gas = gas.toString()
  entry.ms = Date.now() - started
  await cx.world.sync(cx.chain)
  entry.chainTime = cx.world.now
  await cx.backend.append(entry)
  return entry
}

/** What an entry's outcome says, for the screens and the console. */
export function outcomeOf(e: Entry): string {
  if (e.ok) return 'Done'
  return e.rejection?.plain ?? `Not attempted: ${e.error}`
}
