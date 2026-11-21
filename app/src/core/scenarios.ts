// Scenarios S1–S3 as scripts per role. A scenario picks its buildings and people from the seeded neighbourhood
// (the cast) and lists its steps; each step belongs to one role. Any role can be played by a person or by its
// script, and the choice can change at every step.
import type { Chain } from './chain.ts'
import type { Params } from './actions.ts'
import type { World } from './world.ts'

export type Step = {
  id: string
  role: string                 // a name from the cast, e.g. 'seller'
  action: string               // id in the action catalogue
  params: Params               // '$name' refers to the cast or to something an earlier step produced
  say: string                  // what this step shows
  expect?: 'ok' | 'refused'    // 'refused': the point of the step is that the contracts say no
  save?: Record<string, string>   // output of the action -> name for later steps
  check?: undefined
} | {
  id: string
  check: 'approved' | 'not_approved' | 'owner' | 'status'
  params: Params
  say: string
  role?: undefined
}
export type Cast = Record<string, string>      // name -> actor key or token id
export type Script = { id: string; title: string; summary: string; cast: Cast; roles: string[]; focus: string; steps: Step[] }
export type ScenarioDef = { id: string; title: string; summary: string; build(world: World, chain: Chain): Script }

const HA = 'housing_association', VVE = 'owners_association'

function facts(world: World, chain: Chain) {
  const keyOf = (token: string) => { const o = world.owner.get(token); return o ? chain.byAddress.get(o.toLowerCase())?.key : undefined }
  const free = (b: string) => world.statusOf(b) === 0 && world.proposalsOf(b).length === 0
    && [b, ...world.buildings.get(b)!.units].every((t) => world.statusOf(t) === 0 && !world.openSaleOf(t))
  const blocks = [...world.buildings.values()].filter((b) => b.units.length >= 3 && free(b.id))
  const houses = [...world.buildings.values()].filter((b) => b.units.length === 1 && free(b.id))
  const privateOwners = chain.actors.filter((a) => a.key.startsWith('owner_')).map((a) => a.key)
  return { keyOf, blocks, houses, privateOwners }
}
function finish(def: { id: string; title: string; summary: string }, cast: Cast, focus: string, steps: Step[]): Script {
  const roles = [...new Set(steps.flatMap((s) => (s.role ? [s.role] : [])))]
  return { ...def, cast, roles, focus, steps: steps.map((s, i) => ({ ...s, id: `${def.id}.${i + 1}` })) as Step[] }
}
const step = (role: string, action: string, params: Params, say: string, extra: Partial<Step> = {}): Step =>
  ({ id: '', role, action, params, say, ...extra }) as Step
const check = (kind: 'approved' | 'not_approved' | 'owner' | 'status', params: Params, say: string): Step =>
  ({ id: '', check: kind, params, say })

// ---------------------------------------------------------------- S1: sale of a unit
function castSale(world: World, chain: Chain) {
  const f = facts(world, chain)
  for (const b of f.blocks.filter((x) => x.units.length <= 12)) {
    const unit = b.units.find((u) => f.keyOf(u)?.startsWith('owner_') && world.labelOf(u)?.valid)
    const neighbourUnit = b.units.find((u) => f.keyOf(u) === HA)
    if (!unit || !neighbourUnit) continue
    const seller = f.keyOf(unit)!
    const buyer = f.privateOwners.find((k) => k !== seller && !b.units.some((u) => f.keyOf(u) === k))
    if (!buyer) continue
    return { building: b.id, unit, seller, buyer, neighbour: HA }
  }
  throw new Error('no suitable building for a sale in the current state')
}

const S1: ScenarioDef = {
  id: 'S1', title: 'Sale of a unit',
  summary: 'An owner sells one apartment. The record, the components and the vote follow the unit; nobody else has a say.',
  build(world, chain) {
    const c = castSale(world, chain)
    const cast: Cast = { ...c, notary: 'notary', surveyor: 'surveyor' }
    return finish(this, cast, c.building, [
      step('seller', 'sale.transfer', { property: '$unit', to: '$buyer' }, 'The seller tries to hand the unit over directly. Without a notary the registry refuses.', { expect: 'refused' }),
      step('seller', 'comp.allow', { property: '$unit', installer: '$surveyor', days: '30' }, 'The seller lets a surveyor record what is in the unit.'),
      step('surveyor', 'comp.record', { property: '$unit', uid: 'window-S1-W03', description: 'Timber window, HR++ glazing, 2015' }, 'The surveyor records a window as part of the unit.', { save: { component: 'window' } }),
      step('neighbour', 'gov.propose', { building: '$building', decision: 'shared_parts', plan: 'Replace the shared roof covering', days: '30' }, 'Meanwhile a vote on the shared roof opens in the building.', { save: { proposal: 'vote' } }),
      step('notary', 'sale.open', { property: '$unit', buyer: '$buyer', deed: 'Deed of transfer, unit' }, 'The notary opens an escrow that names the buyer.'),
      step('seller', 'sale.transfer', { property: '$unit', to: '$buyer' }, 'Now the same transfer goes through.'),
      check('owner', { token: '$unit', is: '$buyer' }, 'The buyer owns the unit. Its label and its window came along without any further step.'),
      step('seller', 'comp.remove', { component: '$window', to: '$seller' }, 'The former owner tries to take the window out. Control went with the unit.', { expect: 'refused' }),
      step('seller', 'gov.consent', { proposal: '$vote', unit: '$unit' }, 'The former owner tries to vote with the unit.', { expect: 'refused' }),
      step('buyer', 'gov.consent', { proposal: '$vote', unit: '$unit' }, 'The buyer votes with the unit’s weight, in a vote that started before the sale.'),
    ])
  },
}

const S1P: ScenarioDef = {
  id: 'S1-paid', title: 'Sale of a unit, with payment',
  summary: 'The same sale with the money on the same chain: token, price and fee move together or not at all.',
  build(world, chain) {
    const c = castSale(world, chain)
    const cast: Cast = { ...c, notary: 'notary', bank: 'bank' }
    return finish(this, cast, c.building, [
      step('notary', 'paid.open', { property: '$unit', buyer: '$buyer', price: '350000', fee: '7000', days: '90', agreement: 'Private sales agreement' }, 'The notary records the terms: buyer, price, fee and deadline.', { save: { sale: 'sale' } }),
      step('seller', 'paid.accept', { sale: '$sale' }, 'The seller accepts exactly these terms.'),
      step('bank', 'money.issue', { to: '$buyer', amount: '357000' }, 'The bank makes the buyer’s money available as payment tokens.'),
      step('buyer', 'paid.deposit', { sale: '$sale', amount: '100000' }, 'The buyer pays in a first part.'),
      step('notary', 'paid.settle', { sale: '$sale', deed: 'Deed of transfer, unit' }, 'The notary tries to settle. The escrow refuses until the full amount is there.', { expect: 'refused' }),
      step('buyer', 'paid.deposit', { sale: '$sale' }, 'The buyer pays in the rest.'),
      step('notary', 'paid.settle', { sale: '$sale', deed: 'Deed of transfer, unit' }, 'One transaction: the unit goes to the buyer, the price to the seller, the fee to the notary.'),
      check('owner', { token: '$unit', is: '$buyer' }, 'The buyer owns the unit and the seller holds the price.'),
    ])
  },
}

// ---------------------------------------------------------------- S2: voting weights shift
const S2: ScenarioDef = {
  id: 'S2', title: 'Voting weights shift as units are sold',
  summary: 'A housing association holds the majority in a building and sells units one by one. Its say shrinks with every sale.',
  build(world, chain) {
    const f = facts(world, chain)
    for (const b of f.blocks.filter((x) => x.units.length >= 4 && x.units.length <= 12)) {
      const share = (u: string) => world.units.get(u)!.share
      const total = b.units.reduce((n, u) => n + share(u), 0)
      const mine = b.units.filter((u) => f.keyOf(u) === HA).sort((x, y) => share(y) - share(x))
      let held = mine.reduce((n, u) => n + share(u), 0)
      if (held * 2 <= total || mine.length < 2) continue
      const sold: string[] = []
      while (held * 2 > total) { const u = mine[sold.length]; sold.push(u); held -= share(u) }
      if (sold.length >= mine.length) continue                     // the association keeps at least one unit
      const buyer = f.privateOwners.find((k) => !b.units.some((u) => f.keyOf(u) === k)) ?? f.privateOwners[0]
      const cast: Cast = { building: b.id, association: HA, buyer, notary: 'notary' }
      sold.forEach((u, i) => { cast[`unit${i + 1}`] = u })
      const pct = (n: number) => `${Math.round((100 * n) / total)} %`
      return finish(this, cast, b.id, [
        step('association', 'gov.propose', { building: '$building', decision: 'shared_parts', plan: 'Renew the shared roof', days: '30' }, `The housing association holds ${pct(held + sold.reduce((n, u) => n + share(u), 0))} of the shares and proposes a new roof.`, { save: { proposal: 'roof' } }),
        step('association', 'gov.consent', { proposal: '$roof' }, 'It consents with all its units.'),
        check('approved', { proposal: '$roof' }, 'Approved: the association decides on shared parts alone.'),
        ...sold.flatMap((_, i) => [
          step('notary', 'sale.open', { property: `$unit${i + 1}`, buyer: '$buyer', deed: `Deed of transfer ${i + 1}` }, `The association sells unit ${i + 1} of ${sold.length}: the notary opens the escrow.`),
          step('association', 'sale.transfer', { property: `$unit${i + 1}`, to: '$buyer' }, 'The unit goes to the buyer, and its voting weight with it.'),
        ]),
        step('association', 'gov.propose', { building: '$building', decision: 'shared_parts', plan: 'Solar panels on the shared roof', days: '30' }, `The association now holds ${pct(held)} and proposes solar panels.`, { save: { proposal: 'solar' } }),
        step('association', 'gov.consent', { proposal: '$solar' }, 'It consents with the units it still has.'),
        check('not_approved', { proposal: '$solar' }, 'Not approved: it no longer holds more than half.'),
        step('buyer', 'gov.consent', { proposal: '$solar' }, 'The new owner agrees.'),
        check('approved', { proposal: '$solar' }, 'Approved with the new owner’s weight.'),
        check('approved', { proposal: '$roof' }, 'The earlier decision keeps the weights of its own moment and stays approved.'),
      ])
    }
    throw new Error('no building where the housing association holds a majority in the current state')
  },
}

// ---------------------------------------------------------------- S3: demolition with a refusing owner, and reuse
const S3: ScenarioDef = {
  id: 'S3', title: 'Demolition with a refusing owner, and reuse',
  summary: 'Most owners want to demolish, one refuses. A court ruling unblocks it; components leave the building and one is reused elsewhere.',
  build(world, chain) {
    const f = facts(world, chain)
    for (const b of f.blocks.filter((x) => x.units.length <= 8 && f.keyOf(x.id) === VVE)) {
      const owners = [...new Set(b.units.map((u) => f.keyOf(u)!))]
      const refuser = owners.find((k) => k.startsWith('owner_'))
      if (!refuser || !owners.includes(HA) || owners.length > 4) continue
      const others = owners.filter((k) => k !== refuser && k !== HA)
      const refusedUnit = b.units.find((u) => f.keyOf(u) === refuser)!
      const house = f.houses.find((h) => { const k = f.keyOf(h.id); return k && k.startsWith('owner_') && !owners.includes(k) })
      if (!house) continue
      const cast: Cast = {
        building: b.id, unit: refusedUnit, association: HA, owners_association: VVE, refuser, house: house.id,
        house_owner: f.keyOf(house.id)!, municipality: 'municipality', court: 'court', surveyor: 'surveyor',
        reclaimer: 'reclaimer', registry: 'oracle', notary: 'notary',
      }
      others.forEach((k, i) => { cast[`owner${i + 1}`] = k })
      return finish(this, cast, b.id, [
        step('owners_association', 'comp.allow', { property: '$building', installer: '$surveyor', days: '30' }, 'The owners’ association lets a surveyor record the shared parts.'),
        step('refuser', 'comp.allow', { property: '$unit', installer: '$surveyor', days: '30' }, 'One private owner lets the surveyor into their unit.'),
        step('surveyor', 'comp.record', { property: '$building', uid: 'roof-beam-S3-B12', description: 'Glulam roof beam, 6.2 m' }, 'A roof beam is recorded as a shared part of the building.', { save: { component: 'beam' } }),
        step('surveyor', 'comp.record', { property: '$unit', uid: 'window-S3-W03', description: 'Timber window, HR++ glazing, 2015' }, 'A window is recorded in the private owner’s unit.', { save: { component: 'window' } }),
        step('association', 'gov.propose', { building: '$building', decision: 'deconstruction', plan: 'Redevelopment plan: demolish and rebuild', days: '30' }, 'The housing association proposes to demolish. This needs every owner.', { save: { proposal: 'plan' } }),
        step('association', 'gov.consent', { proposal: '$plan' }, 'The housing association consents with all its units.'),
        ...others.map((_, i) => step(`owner${i + 1}`, 'gov.consent', { proposal: '$plan' }, 'Another owner consents.')),
        step('refuser', 'gov.object', { proposal: '$plan' }, 'One private owner objects.'),
        step('municipality', 'permit.demolition', { building: '$building', reference: 'Demolition permit 2026-123' }, 'The municipality issues the demolition permit.'),
        step('association', 'life.deconstruct', { building: '$building', proposal: '$plan' }, 'The association tries to start. One objection is enough to block it.', { expect: 'refused' }),
        step('court', 'gov.override', { proposal: '$plan', ruling: 'Court ruling C/13/2026/789' }, 'After a legal procedure off-chain, the court records its ruling.'),
        step('association', 'life.deconstruct', { building: '$building', proposal: '$plan' }, 'Deconstruction starts. The building and all its units are locked.'),
        step('notary', 'sale.open', { property: '$unit', buyer: '$house_owner', deed: 'Deed of transfer' }, 'A notary tries to open a sale in the building. Sales have stopped.', { expect: 'refused' }),
        step('registry', 'life.demolish', { building: '$building' }, 'The registry tries to confirm demolition while components are still inside.', { expect: 'refused' }),
        step('owners_association', 'comp.remove', { component: '$beam', to: '$reclaimer' }, 'The shared beam goes to the reclaim company.'),
        step('refuser', 'comp.remove', { component: '$window', to: '$reclaimer' }, 'The window is still the private owner’s to release, and goes to the reclaim company.'),
        step('registry', 'life.demolish', { building: '$building' }, 'The registry confirms demolition. The tokens stay as history.'),
        step('house_owner', 'comp.allow', { property: '$house', installer: '$reclaimer', days: '30' }, 'Elsewhere in the neighbourhood, a house owner hires the reclaim company.'),
        step('reclaimer', 'comp.install', { component: '$window', property: '$house' }, 'The reclaimed window is installed in that house, with its history.'),
      ])
    }
    throw new Error('no suitable building for a demolition in the current state')
  },
}

export const SCENARIOS: ScenarioDef[] = [S1, S1P, S2, S3]
