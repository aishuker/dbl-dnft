# Using Dynamic NFTs for Circular Real Estate

Research prototype of tokenized building records for the **use and end-of-life phases** of buildings.
One building = one ERC-721 token, one dwelling = one unit token, one building component = one component token,
all linked. Records change only through attestations by accountable parties (assessor, notary, municipality,
reclaim company), and a governance module encodes which consents each lifecycle action requires.

This work specifies, implements and tests the dynamic-NFT layer of the hybrid framework of
Kerimzhanova and Dounas (2026). It covers the phase between design-stage and second-life material marketplaces.

> **Status (November 2026):** research prototype, not audited. Do not use in production.
> Governance rules are configurable and illustrative; they are not a legal analysis of any jurisdiction.

## Repository structure

```
contracts/                 Solidity smart contracts (Foundry)
  src/                     the contracts
  script/                  Deploy.s.sol: deploys and connects them
  src/interfaces/          their interfaces
  test/                    unit, scenario, invariant and symbolic tests
scripts/local_chain.sh     local chain: deploy, seed the neighbourhood, replay October
analysis/                  Python: registry data, passports, EP-online analysis
  replay/                  seeds a local chain from passports v1 and replays the October events on it
  notebooks/               02_neighbourhood.ipynb, 03_ep_online_month.ipynb
  schemas/                 JSON Schemas + JSON-LD context for building and component metadata
  results/                 neighbourhood passports (v1, v2) and summary table
  figures/                 paper figures (PDF, PNG)
  data/                    raw downloads and caches (local only, not in Git)
```

## Smart contracts

| Contract | Purpose |
|---|---|
| `PropertyRegistry` | Building and unit tokens (ERC-721 + ERC-4906) bound to BAG identifiers; metadata pointer; transfers only via notary escrow; lifecycle ACTIVE → DECONSTRUCTION → DEMOLISHED (frozen). Units follow their building's status. |
| `AttestationHub` | The only way a record changes: role-based attestations (energy label, permit, demolition permit, inspection) with a validity date evaluated at read time; replacements supersede earlier attestations; revocation; batches anchored as one Merkle root with per-building metadata updates. |
| `ComponentToken` | One ERC-721 token per reclaimable component (window, beam, door, ...). |
| `Composition` | Links components to buildings or units. Installed components are held in custody; control follows the owner of the parent; attaching needs the owner's and the holder's consent; surveyors can record components of existing buildings. |
| `GovernanceModule` | Rule table per action (weighted majority or all owners, optional occupant consent, override authority); proposals with share-weighted votes snapshotted at creation; overrides by a legal authority; each approval used once and only within an execution window. |
| `SaleEscrow` | Optional sale path with a payment token: the notary opens a sale, the seller accepts, buyer and bank deposit, and one transaction moves the property token, the price and the fee. Cancelled or expired sales refund every depositor. `mocks/MockEMT` is a stand-in euro token. |

Built with Solidity 0.8.24, OpenZeppelin Contracts v5.1.0 and Foundry. Only final token standards are used.

### Running the tests

Requirements: [Foundry](https://book.getfoundry.sh/).

```bash
cd contracts
git submodule update --init --recursive          # OpenZeppelin and forge-std
forge test --no-match-contract InvariantsTest     # unit and scenario tests (seconds)
forge test --match-contract InvariantsTest -vv    # invariant tests (about 2 minutes)
forge test --gas-report                           # gas per function
```

| Test file | Tests | Covers |
|---|---|---|
| `PropertyRegistry.t.sol` | 11 | Minting, metadata versions, notary-gated sale |
| `AttestationHub.t.sol` | 18 | Roles per kind, supersession, expiry without transaction, revocation, batches and Merkle proofs |
| `Composition.t.sol` | 19 | Two consents, custody, control after sale, surveys, reuse in another building, sale cost independent of component count |
| `GovernanceModule.t.sol` | 23 | Majority and unanimity rules, refusal and court override, occupant consent, vote transfer on sale, rule snapshots |
| `Lifecycle.t.sol` | 12 | Scenario S3: demolition with a refusing owner, end to end |
| `Scenarios.t.sol` | 4 | Scenario S1 (sale of a unit) and S2 (splitting a building, shifting voting weights) |
| `Hardening.t.sol` | 16 | Regression tests: holder consent bound to one property, no zero-share units, approvals expire, batch attestations anchored as current |
| `SaleEscrow.t.sol` | 19 | Atomic settlement with a payment token, refunds, deadlines, coexistence with the notary-gated path |
| `Invariants.t.sol` | 9 | Random action sequences (256 runs × 500 calls) including an attacker and paid sales: custody ⇔ parent, consistent parent/child records, constant shares, valid properties, no theft from custody, no pull through a standing approval, escrow money conserved, settlements complete |
| `Symbolic.t.sol` | 5 | Symbolic proofs (Halmos, not run by `forge test`): no transfer without escrow, escrow transfer only to the named buyer, attach needs the holder's consent, unanimity needs every owner, settlement is all-or-nothing |

Static analysis and symbolic checks (optional; Python 3.10+):

```bash
cd contracts
python3 -m venv .venv && .venv/bin/pip install slither-analyzer halmos
.venv/bin/slither . --filter-paths "lib|test"                # static analysis
.venv/bin/halmos --match-contract SymbolicTest --solver-timeout-assertion 60000
```

Slither's remaining results were reviewed: the two "arbitrary from in transferFrom" hits are the `attach` and `settle`
transfers, which require the holder's consent and the seller's acceptance; the others are timestamp comparisons and style notes.

### Deployment order

1. Deploy `PropertyRegistry`, `AttestationHub`, `ComponentToken`, `Composition`, `GovernanceModule`.
2. `registry.setLinks(governance, hub, composition)` and `componentToken.setComposition(composition)`.
3. Grant roles: registry `UPDATER_ROLE` → hub; governance `EXECUTOR_ROLE` → registry; component `MINTER_ROLE` → composition;
   plus oracle, notary, assessor, municipality, surveyor and legal-authority roles. In a real deployment the admin is a consortium multisig.
4. Optional payment path: deploy `SaleEscrow`, grant it the registry's `NOTARY_ROLE`, and grant notaries its own `NOTARY_ROLE`.

`script/Deploy.s.sol` does steps 1, 2 and 4 and the contract-to-contract roles of step 3, and writes the addresses to
`deployments/<chainId>.json`. See `setUp()` in `test/Lifecycle.t.sol` for a complete example with all roles.

### Local chain with the neighbourhood

```bash
scripts/local_chain.sh --replay        # needs Foundry and analysis/.venv (see below); about 2 minutes
```

This starts a local chain (anvil) dated 30 September 2026, deploys the contracts, mints the 329 buildings and 2,638 units
of passports v1 with their 1,556 current energy labels (`analysis/replay/seed.py`), replays the 71 October label events
and compares the chain with passports v2 (`analysis/replay/replay.py`). The chain keeps running for other tools
(RPC `http://127.0.0.1:8545`); on Ctrl-C its state is saved to `analysis/data/chain/state.json`.

Metadata pointers are real CIDs (CIDv1, raw, sha2-256) of the passport JSON, computed without an IPFS node.
Owners are synthetic test accounts: the registries used here do not say who owns a building.

## Data analysis

Requirements: Python 3.11+.

```bash
cd analysis
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
nbstripout --install                              # strip notebook outputs from commits
```

Data sources (open Dutch registry data):
- **BAG** buildings and dwelling units, via the PDOK OGC API
- **CBS Wijken en Buurten 2025** neighbourhood boundaries
- **EP-online** energy labels (RVO): daily mutation files and monthly total files

| Notebook | Does |
|---|---|
| `02_neighbourhood.ipynb` | Builds passports v1 (1 Oct 2026) for Zuidwestkwadrant-Zuid, Amsterdam (BU0363FJ04): 329 buildings, 2,638 dwellings. Needs the EP-online total file of 1 Oct 2026. |
| `03_ep_online_month.ipynb` | Analyses national label traffic for October 2026, replays the month's events on passports v1, checks the result against the 1 Nov 2026 registry, writes passports v2, the summary table and the figures. |

Place EP-online downloads in `analysis/data/raw/ep-online/mutations/` (daily zips) and `analysis/data/raw/ep-online/total/`
(total file). Raw downloads are not included because of their size. The passports in `analysis/results/neighbourhood/`
contain only public registry data (BAG identifiers and attributes, energy labels).

### Key results (October 2026)

| Finding | Value |
|---|---|
| National label registrations | 83,517 in 31 days (≈ 2,700 per working day) |
| Replacements of an existing label | 52.6 % |
| Genuine withdrawals | 300 (0.4 %) |
| Labels for new builds not yet in BAG | 10.1 % |
| Labels arriving in bursts of ≥ 10 per building per day | 26.2 % |
| Batches per certificate holder per day | 2,813 instead of 83,517 transactions (97 % fewer) |
| Neighbourhood replay against the 1 Nov registry | 0 mismatches; 8 labels expired without a registry event |
| Buildings needing a new passport version | 13 of 329 |

### On-chain replay of October 2026 (neighbourhood, local chain)

| Finding | Value |
|---|---|
| Buildings pointing to the right passport version on 1 Nov | 329 of 329 (7 moved to v2, 322 unchanged) |
| Dwellings whose current label and validity equal the registry | 2,638 of 2,638 |
| Labels expired during the month | 8, with 0 transactions |
| One batch per registry message | 71 transactions, 9.59 M gas (135,000 per label) |
| One batch per day | 8 transactions, 1.13 M gas (16,000 per label, 88 % less) |
| Making each batched label the unit's current attestation | 71 more transactions, 17.39 M gas (245,000 per label) |
| Onboarding the neighbourhood | 4,523 transactions, 893 M gas (buildings 45 M, units 554 M, labels 294 M) |

A batch alone leaves each label provable with a Merkle proof and moves the building's passport pointer; the unit's
on-chain "current label" only changes when the label is anchored, which costs more than the batch saves. Before anchoring,
67 of the 2,638 dwellings still showed their September state on-chain. Batches are formed per day because the passports
do not keep the certificate holder. Numbers are in `analysis/results/onchain_replay_summary.csv`.

## Citation

To be added after publication.

## License

Code: MIT (see `LICENSE`). Data sources keep their own licences.
