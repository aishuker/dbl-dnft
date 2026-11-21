// Chain access shared by the web app and the headless runner. No browser APIs in this folder.
import {
  createPublicClient, createTestClient, createWalletClient, decodeErrorResult, http, keccak256, toBytes,
  BaseError, type Abi, type Address, type Hex, type Log,
} from 'viem'
import { foundry } from 'viem/chains'
import {
  addresses, AttestationHubAbi, ComponentTokenAbi, CompositionAbi, GovernanceModuleAbi, MockEMTAbi,
  PropertyRegistryAbi, SaleEscrowAbi,
} from '../chain/abis.ts'

export const CONTRACTS = {
  registry:    { address: addresses.PropertyRegistry as Address, abi: PropertyRegistryAbi as Abi },
  hub:         { address: addresses.AttestationHub as Address,   abi: AttestationHubAbi as Abi },
  components:  { address: addresses.ComponentToken as Address,   abi: ComponentTokenAbi as Abi },
  composition: { address: addresses.Composition as Address,      abi: CompositionAbi as Abi },
  governance:  { address: addresses.GovernanceModule as Address, abi: GovernanceModuleAbi as Abi },
  escrow:      { address: addresses.SaleEscrow as Address,       abi: SaleEscrowAbi as Abi },
  eur:         { address: addresses.MockEMT as Address,          abi: MockEMTAbi as Abi },
} as const
export type ContractName = keyof typeof CONTRACTS

const ALL_ABI: Abi = Object.values(CONTRACTS).flatMap((c) => c.abi as readonly any[])
export const ERRORS_ABI: Abi = dedupe(ALL_ABI.filter((x) => x.type === 'error'))
export const EVENTS_ABI: Abi = dedupe(ALL_ABI.filter((x) => x.type === 'event'))

function dedupe(items: readonly any[]): Abi {
  const seen = new Set<string>()
  return items.filter((x) => {
    const key = `${x.name}(${x.inputs.map((i: any) => i.type + (i.indexed ? '!' : '')).join(',')})`
    return seen.has(key) ? false : (seen.add(key), true)
  }) as Abi
}

export const id = (text: string): Hex => keccak256(toBytes(text))
export const KIND = {
  ENERGY_LABEL: id('ENERGY_LABEL'), PERMIT: id('PERMIT'), DEMOLITION_PERMIT: id('DEMOLITION_PERMIT'),
  INSPECTION: id('INSPECTION'), OCCUPANT_CONSENT: id('OCCUPANT_CONSENT'),
} as const
export const ACTION = {
  SHARED_PARTS: id('SHARED_PARTS'), START_DECONSTRUCTION: id('START_DECONSTRUCTION'),
  RENOVATE_OCCUPIED: id('RENOVATE_OCCUPIED'),
} as const
const ROLE_NAMES = ['ORACLE_ROLE', 'NOTARY_ROLE', 'UPDATER_ROLE', 'ASSESSOR_ROLE', 'MUNICIPALITY_ROLE',
  'RECLAIMER_ROLE', 'INVENTORY_ROLE', 'LEGAL_AUTHORITY_ROLE', 'EXECUTOR_ROLE', 'ISSUER_ROLE', 'MINTER_ROLE']
export const NAMES: Record<string, string> = Object.fromEntries([
  ...ROLE_NAMES.map((n) => [id(n), n]),
  ...Object.entries(KIND).map(([n, h]) => [h, n]),
  ...Object.entries(ACTION).map(([n, h]) => [h, n]),
  ['0x' + '0'.repeat(64), 'DEFAULT_ADMIN_ROLE'],
])

// ---------------------------------------------------------------- actors (the 20 unlocked local accounts)
export type RoleKind = 'admin' | 'oracle' | 'notary' | 'assessor' | 'municipality' | 'surveyor' | 'reclaimer'
  | 'court' | 'bank' | 'manufacturer' | 'owner'
export type Actor = { key: string; name: string; kind: RoleKind; address: Address; blurb: string }

const ACTOR_DEFS: [string, string, RoleKind, string][] = [
  ['admin', 'Protocol admin', 'admin', 'Grants roles. Takes no part in the scenarios.'],
  ['oracle', 'Registry (BAG)', 'oracle', 'Registers buildings and units, confirms demolition.'],
  ['notary', 'Notary', 'notary', 'Opens and settles sales.'],
  ['assessor', 'Energy assessor', 'assessor', 'Issues energy labels.'],
  ['municipality', 'Municipality', 'municipality', 'Issues permits.'],
  ['surveyor', 'Surveyor', 'surveyor', 'Records components already in a building.'],
  ['reclaimer', 'Reclaim company', 'reclaimer', 'Takes out, inspects and reinstalls components.'],
  ['court', 'Court', 'court', 'Can override a refusal after a legal procedure.'],
  ['bank', 'Bank', 'bank', 'Issues the payment token.'],
  ['manufacturer', 'Manufacturer', 'manufacturer', 'Mints tokens for new components.'],
  ['owners_association', 'Owners’ association', 'owner', 'Holds the building tokens of multi-unit buildings.'],
  ['housing_association', 'Housing association', 'owner', 'Owns many units across the neighbourhood.'],
  ...['Anna', 'Bram', 'Chris', 'Daan', 'Eva', 'Fleur', 'Gijs', 'Hanna'].map((n, i) =>
    [`owner_${i + 1}`, n, 'owner', 'Private owner; can also act as a buyer.'] as [string, string, RoleKind, string]),
]

export type Call = { contract: ContractName; fn: string; args: unknown[]; note?: string }
export type Sent = { hash: Hex; gas: bigint; block: bigint; logs: Log[] }
export type Rejection = { error: string; args: string[]; plain: string; contract: ContractName; fn: string }

export class Rejected extends Error {
  constructor(public rejection: Rejection) { super(rejection.plain) }
}

export class Chain {
  pub; wallet; test
  actors: Actor[] = []
  byAddress = new Map<string, Actor>()
  byKey = new Map<string, Actor>()

  constructor(public rpc = 'http://127.0.0.1:8545') {
    const transport = http(rpc, { timeout: 60_000 })     // no batching: anvil answers batches slowly
    this.pub = createPublicClient({ chain: foundry, transport, pollingInterval: 500, cacheTime: 0 })
    this.wallet = createWalletClient({ chain: foundry, transport })
    this.test = createTestClient({ chain: foundry, transport, mode: 'anvil' })
  }

  async init() {
    const accounts = await this.wallet.getAddresses()
    if (accounts.length < ACTOR_DEFS.length) throw new Error('the local chain needs 20 unlocked accounts')
    this.actors = ACTOR_DEFS.map(([key, name, kind, blurb], i) => ({ key, name, kind, blurb, address: accounts[i] }))
    for (const a of this.actors) { this.byAddress.set(a.address.toLowerCase(), a); this.byKey.set(a.key, a) }
    return this
  }

  actor(keyOrAddress: string): Actor {
    const a = this.byKey.get(keyOrAddress) ?? this.byAddress.get(keyOrAddress.toLowerCase())
    if (!a) throw new Error(`unknown actor ${keyOrAddress}`)
    return a
  }

  nameOf(address: string): string {
    const lower = address.toLowerCase()
    const a = this.byAddress.get(lower)
    if (a) return a.name
    for (const [name, c] of Object.entries(CONTRACTS)) if (c.address.toLowerCase() === lower) return `contract:${name}`
    return address.slice(0, 6) + '…' + address.slice(-4)
  }

  read<T = any>(contract: ContractName, fn: string, args: unknown[] = []): Promise<T> {
    const c = CONTRACTS[contract]
    return this.pub.readContract({ address: c.address, abi: c.abi, functionName: fn, args }) as Promise<T>
  }

  async now(): Promise<number> {
    return Number((await this.pub.getBlock({ blockTag: 'latest' })).timestamp)
  }

  /** Checks the call first; a refusal by a contract is thrown as Rejected and nothing is sent. */
  async send(from: Address, call: Call): Promise<Sent> {
    const c = CONTRACTS[call.contract]
    try {
      await this.pub.simulateContract({ address: c.address, abi: c.abi, functionName: call.fn, args: call.args, account: from })
    } catch (e) {
      throw new Rejected(explain(e, call, this))
    }
    const hash = await this.wallet.writeContract({
      address: c.address, abi: c.abi, functionName: call.fn, args: call.args, account: from, chain: foundry, gas: 5_000_000n,
    })
    const receipt = await this.pub.waitForTransactionReceipt({ hash, pollingInterval: 50 })
    if (receipt.status !== 'success') {
      throw new Rejected({ error: 'Reverted', args: [], plain: 'The transaction was reverted.', contract: call.contract, fn: call.fn })
    }
    return { hash, gas: receipt.gasUsed, block: receipt.blockNumber, logs: receipt.logs as Log[] }
  }

  // ---- facilitator controls (local chain only)
  async advanceTime(seconds: number) {
    await this.test.increaseTime({ seconds })
    await this.test.mine({ blocks: 1 })
  }
  async setTime(timestamp: number) {
    await this.test.setNextBlockTimestamp({ timestamp: BigInt(timestamp) })
    await this.test.mine({ blocks: 1 })
  }
  snapshot(): Promise<Hex> { return this.test.snapshot() }
  revert(snapshotId: Hex) { return this.test.revert({ id: snapshotId }) }
}

// ---------------------------------------------------------------- refusals in plain words
const STATUS = ['active', 'in escrow', 'under deconstruction', 'demolished']
const PLAIN: Record<string, (a: string[]) => string> = {
  AccessControlUnauthorizedAccount: (a) => `Refused: ${a[0]} does not hold the role this action needs (${a[1]}).`,
  TransferNotAuthorised: (a) => `Refused: a property can only go to the buyer named in an escrow that a notary opened. No such escrow names ${a[1]}.`,
  WrongStatus: (a) => `Refused: the property is ${STATUS[Number(a[1])] ?? a[1]}, and this action is not allowed in that state.`,
  StaleVersion: () => 'Refused: the record changed in the meantime; the update was based on an older version.',
  UnknownToken: () => 'Refused: no such property token.',
  NotABuilding: () => 'Refused: this action applies to a building, not to a unit.',
  ZeroShare: () => 'Refused: a unit needs a share greater than zero.',
  ProposalMismatch: () => 'Refused: this proposal is for another building or another kind of decision.',
  NotOwnerOrProposer: (a) => `Refused: only the building owner or the proposer can start deconstruction, not ${a[1]}.`,
  MissingDemolitionPermit: () => 'Refused: the building has no valid demolition permit from the municipality.',
  ComponentsRemaining: (a) => `Refused: ${a[1]} component(s) are still installed. They have to leave the building first.`,
  NotApproved: () => 'Refused: the proposal does not have the consents it needs, or its approval has lapsed.',
  AlreadyExecuted: () => 'Refused: this approval was already used.',
  NotEligibleProposer: (a) => `Refused: ${a[0]} owns neither the building nor one of its units.`,
  NotVoter: () => 'Refused: this unit had no vote when the proposal was made.',
  NotOwnerOfUnit: (a) => `Refused: ${a[1]} does not own this unit, so cannot vote with it.`,
  VotingClosed: () => 'Refused: voting on this proposal is closed.',
  NoOverridePossible: () => 'Refused: the rules allow no override for this kind of decision.',
  NotOverrideAuthority: (a) => `Refused: ${a[1]} is not an authority that can override this decision.`,
  IncompleteUnits: () => 'Refused: the list of units does not cover all shares of the building.',
  UnknownProposal: () => 'Refused: no such proposal.',
  BuildingNotActive: () => 'Refused: the building is not active.',
  NotAuthorisedForKind: (a) => `Refused: ${a[1]} is not an authorised issuer for this kind of attestation (${a[0]}).`,
  NotIssuerOrAdmin: (a) => `Refused: only the issuer can withdraw this attestation, not ${a[1]}.`,
  AlreadyRevoked: () => 'Refused: already withdrawn.',
  UnknownAttestation: () => 'Refused: no such attestation.',
  NotPropertyOwner: (a) => `Refused: ${a[1]} does not own this property. Control over components follows the owner.`,
  NotAuthorisedToInstall: (a) => `Refused: ${a[1]} is neither the owner nor an installer the owner approved.`,
  PropertyNotAvailable: (a) => `Refused: the property is ${STATUS[Number(a[1])] ?? a[1]}; components cannot be changed this way now.`,
  AlreadyAttached: () => 'Refused: this component is already installed in a property.',
  NotAttached: () => 'Refused: this component is not installed anywhere.',
  NotComponentHolder: (a) => `Refused: ${a[1]} does not hold this component.`,
  NoHolderConsent: () => 'Refused: the holder of the component has not offered it to this property.',
  UseCompositionToInstall: () => 'Refused: components enter a building only through an installation, not a plain transfer.',
  SaleNotOpen: () => 'Refused: this sale is not open.',
  SaleAlreadyOpen: () => 'Refused: there is already an open sale for this property.',
  BadTerms: () => 'Refused: the terms of the sale are not valid (buyer, price or deadline).',
  PropertyNotActive: () => 'Refused: the property is not active.',
  NotSeller: (a) => `Refused: ${a[1]} is not the seller in this sale.`,
  NotSaleNotary: (a) => `Refused: only the notary who opened this sale can settle it, not ${a[1]}.`,
  Overfunded: () => 'Refused: this would pay in more than the price and fee.',
  NotFullyFunded: (a) => `Refused: the buyer paid in ${eur(a[1])} of the ${eur(a[2])} due. Nothing moves until the full amount is there.`,
  SellerNotAccepted: () => 'Refused: the seller has not accepted the sale.',
  SellerChanged: () => 'Refused: the property changed hands since the sale was opened.',
  DeadlinePassed: () => 'Refused: the deadline of this sale has passed.',
  DeadlineNotPassed: () => 'Refused: before the deadline only the notary of this sale can cancel it.',
  NothingToRefund: () => 'Refused: nothing to refund. The sale is not cancelled, or this account paid nothing in.',
  ERC721InsufficientApproval: (a) => `Refused: ${a[0]} is neither the owner nor approved by the owner.`,
  ERC721IncorrectOwner: (a) => `Refused: ${a[0]} does not own this token.`,
  ERC721NonexistentToken: () => 'Refused: no such token.',
  ERC721InvalidSender: () => 'Refused: a token with this identifier already exists.',
  ERC20InsufficientBalance: (a) => `Refused: the balance (${eur(a[1])}) is lower than the amount (${eur(a[2])}).`,
  ERC20InsufficientAllowance: () => 'Refused: the payment was not authorised for this amount.',
}
const eur = (cents: string) => `€ ${(Number(cents) / 100).toLocaleString('en-GB')}`

function explain(e: unknown, call: Call, chain: Chain): Rejection {
  const base = { contract: call.contract, fn: call.fn }
  let data: Hex | undefined
  if (e instanceof BaseError) {
    e.walk((x: any) => {
      const d = x?.raw ?? (typeof x?.data === 'string' ? x.data : undefined)
      if (typeof d === 'string' && d.startsWith('0x') && d.length >= 10) { data = d as Hex; return true }
      return false
    })
  }
  if (data) {
    try {
      const d = decodeErrorResult({ abi: ERRORS_ABI, data })
      const args = (d.args ?? []).map((a) => pretty(a, chain))
      const plain = PLAIN[d.errorName]?.(args) ?? `Refused by the contract: ${d.errorName}(${args.join(', ')}).`
      return { ...base, error: d.errorName, args, plain }
    } catch { /* not one of ours */ }
  }
  const message = e instanceof BaseError ? e.shortMessage : String(e)
  return { ...base, error: 'Error', args: [], plain: `Refused: ${message}` }
}

function pretty(value: unknown, chain: Chain): string {
  if (typeof value === 'string' && /^0x[0-9a-fA-F]{40}$/.test(value)) return chain.nameOf(value)
  if (typeof value === 'string' && NAMES[value]) return NAMES[value]
  return String(value)
}
