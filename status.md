# Status

As of 21 November 2026. Steps 1–3 are in pull request #1 (`contract-hardening`, open). Step 4 is on branch
`contract-variants`, and the first iteration of step 5 on branch `prototype`; each builds on the one before.
The plan this status refers to is in [development-plan.md](development-plan.md).

| Step | State |
|---|---|
| 1. Fix the contract flaws and pin them down with tests | Done (`279da9d`) |
| 2. Double-check independently | Done except mutation testing and Aderyn (`9ef9f5c`) |
| 3. Deploy, seed the neighbourhood, replay October 2026 | Done (`7085bbc`) |
| 4. Differential contract variants | Done; results below |
| 5. Visual prototype and evaluation instrumentation | First iteration done; see below |

## What exists

**Contracts** (`contracts/src`, Solidity 0.8.24, OpenZeppelin v5.1.0, Foundry)

| Contract | Role |
|---|---|
| `PropertyRegistry` | Building and unit tokens bound to BAG identifiers; transfers only through a notary escrow; lifecycle ACTIVE → DECONSTRUCTION → DEMOLISHED |
| `AttestationHub` | Role-based attestations with validity evaluated at read time; Merkle batches; `anchorFromBatch` makes a batched attestation the current one |
| `ComponentToken` | One token per reclaimable component |
| `Composition` | Parent–child tree of components under buildings and units, by custody; attaching needs the owner's and the holder's consent |
| `GovernanceModule` | Share-weighted votes per action, court override, approvals usable once and only within an execution window |
| `SaleEscrow` + `mocks/MockEMT` | Optional sale path with a payment token: one transaction moves the property token, the price and the notary fee |

**Checks**

| Check | Result | Last run |
|---|---|---|
| Unit and scenario tests | 122 pass | After step 3 |
| Invariant tests (256 runs × 500 calls) | 9 pass | After step 2; no contract source changed since |
| Halmos symbolic proofs (`test/Symbolic.t.sol`) | 5 of 5 proven | After step 2 |
| Slither | 20 results, all reviewed as benign | After step 2 |

**Local chain and replay** (`scripts/local_chain.sh --replay`, about 2 minutes)

Deploys the contracts on anvil, mints the 329 buildings and 2,638 units of passports v1 with 1,556 current
energy labels, replays the 71 October label events and compares the chain with passports v2.

| Result | Value |
|---|---|
| Buildings pointing to the right passport on 1 Nov | 329 of 329 (7 moved to v2) |
| Dwellings whose current label and validity equal the registry | 2,638 of 2,638 |
| Labels expired during the month | 8, with 0 transactions |
| One batch per registry message | 71 transactions, 9.59 M gas |
| One batch per day | 8 transactions, 1.13 M gas (88 % less) |
| Anchoring each batched label as current | 71 more transactions, 17.39 M gas |
| Onboarding the neighbourhood | 4,523 transactions, 893 M gas |

Result files: `analysis/results/onchain_replay_summary.csv`, `onchain_replay.json`, `onchain_seed.json`.
The seeded chain state is saved locally to `analysis/data/chain/state.json` (not in Git).

## Web prototype (step 5, first iteration)

`scripts/prototype.sh` starts the seeded chain and the app (`app/`, see [app/README.md](app/README.md)).

| Part | State |
|---|---|
| Map of the neighbourhood, coloured by energy label, status or own holdings | Done; 325 of 329 buildings have a shape |
| Role switcher over 20 accounts; 28 actions, each defined once | Done |
| Building view: record, units, attestations, components, decisions, both sale paths | Done |
| Scenarios S1, S1-paid, S2, S3 with a person or a script per role, switchable at every step | Done |
| Session record: actions, refusals with reasons, what was looked at; CSV and JSONL export | Done |
| Reset to the seeded state per session; chain clock that can be moved forward | Done |
| Headless run with every role scripted (`npm run sim`) | Done; all four scenarios finish |
| 3D component view from IFC | Not started |
| Automated tests of the app | None; checked by the headless runs and by hand in a browser |

Checked in a browser: S3 with one role played by hand and the rest scripted, session reset, and moving the
clock ten years (every label expires without a transaction). S1, S1-paid and S2 were run headless only.

## Design comparison (step 4)

Three designs of the building–component structure, run through the same benchmark
(`contracts/variants-bench/`, results in `analysis/results/variants_comparison.csv`).

| | A custody (ours) | B ERC-7401 | C CryptoTwin |
|---|---|---|---|
| Sale with 200 components | 165,000 gas | 170,000 gas | 9,027,000 gas |
| Record one existing component | 242,000 (1 tx) | 376,000 (2 tx) | 481,000 (batched) |
| Install with both consents | 328,000 (3 tx) | 334,000 (2 tx) | 215,000 (2 tx) |
| Link without the owner's consent | refused | pending list | possible |
| Transfer without a notary | refused | refused | possible |
| Installed component sold separately | refused | refused | possible; blocks the property's sale |

- **A and B behave alike on cost and on the checks.** B needs one transaction fewer to install and one more to
  record an existing component.
- **B has two hazards of its own:** anyone can fill a property's 128-place pending list, and a proposal cleared
  with `rejectAllChildren` leaves the component stranded.
- **C's sale cost grows with the component count** (about 44,000 gas each) and its on-chain edges cost about
  387,000 gas each. It has no sale gate and no owner consent for linking.
- **C is licensed AGPL-3.0, this repository MIT.** C is referenced as a submodule and not copied.

## Flaws found and fixed in step 1

| Flaw | How it was established | Fix |
|---|---|---|
| Any property owner could pull a component whose holder had approved the Composition contract | Reproduced with a test | `attach` needs the holder's consent for that property (`offerComponent`) |
| A unit with share 0 blocked every unanimity vote | Reproduced with a test | `mintUnit` rejects share 0 |
| Governance approvals never expired | Read from the code | Execution window (default 180 days) |
| A batched attestation could not become a token's current attestation | Read from the code | `anchorFromBatch` |
| Links could be set to the zero address | Read from the code | Rejected |

Step 2 added two small fixes prompted by Slither: `startDeconstruction` sets the status before calling
governance, and `setComposition` rejects the zero address.

## Findings from the replay

- **Batching and an on-chain current label pull in opposite directions.** A batch makes each label provable and
  moves the building's passport pointer, but the unit's current label stays stale until anchored: 67 dwellings
  still showed their September state. Anchoring costs about 245,000 gas per label, more than the batch saves.
- **Expiry-only buildings get no new on-chain version.** The notebook gives 13 buildings a new passport
  version; 6 of them changed only because a label expired. On-chain their pointer stays at v1.
- **7 registry replacements, 6 on-chain supersessions.** One registry replacement replaced a label that was
  never in the 1 October file.

## Assumptions in the replay

- Batches are formed per day, because the passports do not keep the certificate holder.
- Owners are synthetic test accounts. Houses have one private owner; multi-unit buildings belong to an owners'
  association, with about 40 % of the units held by a housing association.
- A unit's share is its floor area.
- Metadata pointers are real CIDs of the passport JSON, computed locally. Nothing is pinned on IPFS.
- A label is valid through its last day, in UTC.

## Known gaps

- **Mutation testing** has not been set up.
- **Aderyn** could not be installed on this machine (Homebrew, npm and cargo all failed); Slither covers most
  of the same ground.
- **Paid sales are thinly sampled in the invariant runs** (2 settlements and 2 refunds in the run inspected);
  the Halmos settlement proof covers one sale exhaustively.
- **Not audited.** Research prototype only.

## Left open by design

These are choices, not oversights, and each could become a discussion point in the paper.

- Any authorised issuer can repoint a token's whole metadata CID.
- Revoking the current attestation does not restore its predecessor.
- Any minter can claim a component uid first.
- A previous owner's installer approvals carry over to the buyer.
- There is no path for lost keys, inheritance or a court-ordered transfer.
- The property token is not locked while a paid sale is open.

## Decisions waiting for you

1. **Session set-up:** one shared screen with the role switcher, or one laptop per role (`--lan`)? Both work;
   the choice affects room set-up and how the record is read.
2. **Zero-share units:** currently forbidden. Confirm, or say which BAG objects need a share of 0.
3. **Batching versus anchoring:** should readers rely on Merkle proofs (cheap), or should every label be
   current on-chain (expensive)? The replay shows the trade-off; the design has to pick a default.
4. **Merge:** pull request #1 waits for review. `contract-variants` should be merged after it.
5. **Which buildings get an IFC model** for the 3D component view.

Decided on 21 November 2026: sessions are hands-on, with a script per role that can take over any role; the
prototype uses variant A, and variants B and C are kept for a second paper.

## Machine notes

- Slither and Halmos are in `contracts/.venv`; web3 is in `analysis/.venv`. Both are git-ignored.
- The disk is 97 % full (about 15 GB free). `scripts/local_chain.sh` runs anvil with `--prune-history`;
  without it, anvil wrote 15 GB to `~/.foundry/anvil/tmp` in two runs.
