# Development plan

Current progress is in [status.md](status.md).

## Goal

Two things, built together:

1. **Robust smart contracts** for building records as dynamic NFTs: buildings, units and components, with
   attestations, governance and a notary-gated sale.
2. **A visual prototype** that serves as the artefact in a Design Science Research study, to be evaluated
   with stakeholders and reported in a research paper.

The contracts supply the claims the paper can defend (what is enforced, at what cost). The prototype makes
those claims visible to people who do not read Solidity.

## Decisions already taken

| Topic | Decision |
|---|---|
| Component structure | The parent–child tree stays on-chain. Other graph relations (adjacency, load paths) stay off-chain in the metadata. |
| Sale flow | Both paths are kept: the plain notary-gated transfer, and atomic settlement with a payment token (`SaleEscrow`). |
| Main prototype | A web app with a role switcher on a local chain, showing the 329 buildings on a map. |
| Scripted scenarios | Automation scripts drive the same app and chain through scenarios S1–S3. |
| Interface | React, not Streamlit. CryptoTwin's Python pipeline is used only to import IFC models. |
| Evaluation format | Hands-on role play. Every role also has a script that can play it, at any step; with all roles scripted the same set-up is a simulation. |
| Variant | The prototype and the first paper use variant A. Variants B and C are kept for a second paper. |

## Steps

### 1. Fix the contract flaws and pin them down with tests — done

Each flaw found in the review gets a fix and a regression test (`test/Hardening.t.sol`). The payment-token
sale path is added with its own tests (`test/SaleEscrow.t.sol`).

### 2. Double-check independently — done, two items open

The aim is evidence that does not depend on the tests I wrote for my own fixes.

| Method | What it adds | State |
|---|---|---|
| Invariant fuzzing with an attacker, paid sales and refunds | Properties hold over random action sequences | Done, 9 invariants |
| Slither static analysis | Known bug patterns | Done, results reviewed |
| Halmos symbolic checks | Five properties proven for all inputs | Done |
| Mutation testing | Shows whether the tests would notice a broken contract | Open |
| Aderyn | Second static analyser | Not installable on this machine |

### 3. Deploy, seed and replay — done

A deploy script, a seeding script that puts the whole neighbourhood on a local chain, and a replay of the
October 2026 EP-online events compared with passports v2. This is the first evaluation result for the paper
and the data source for the prototype.

### 4. Differential contract variants — done

Three designs for the building–component structure, run through the same scenarios so they can be compared
on numbers and not on argument.

| Variant | Design | Source |
|---|---|---|
| A | Custody: the Composition contract holds installed components | Current contracts |
| B | ERC-7401 nestable tokens: parent–child held in the token standard itself | To build |
| C | `BuildingGraphNFT`: an ERC-998-style single contract with on-chain graph edges | CryptoTwin1, as baseline |

Scenarios:

- **S1** Sale of a unit.
- **S2** Splitting a building, with voting weights shifting.
- **S3** Demolition with a refusing owner, and reuse of components in another building.

Measures:

- Gas per operation (mint, attach, detach, sale, demolition).
- Sale cost as the number of components grows (flat, or growing with the component count?).
- Which of the step 1 flaws each variant is exposed to.
- Which token standards are final and which are drafts.
- Lines of code and number of privileged roles, as rough measures of audit surface.

Delivered: one benchmark that all three variants implement (`contracts/variants-bench/`), variant B on RMRK's
reference implementation, variant C unchanged as a submodule, and the comparison table in
`analysis/results/variants_comparison.csv`. S2 turned out not to depend on the structure and is not compared.
Lines of code and role counts were not tabulated.

### 5. Visual prototype and evaluation instrumentation — first iteration done

Built: the app, the scenarios with a person or script per role, the session record and the headless runs.
Still to do: the 3D component view from IFC, and a pilot session to find what the first iteration gets wrong.

**The app**

- React with a map of the neighbourhood (MapLibre and deck.gl, 3DBAG building shapes).
- A role switcher: owner, buyer, notary, assessor, municipality, surveyor, reclaimer, court, bank.
  Each role sees the actions the contracts allow it, against the seeded local chain.
- A building view: passport versions, attestations with validity, units and owners, governance proposals.
- A 3D component view for buildings that have an IFC model, with components imported through the
  CryptoTwin pipeline.
- A sale view showing both paths side by side: notary-gated only, and settlement with the payment token.

**Scripted scenarios**

- Scripts that play S1–S3 step by step on the same chain, so a session can be run as a guided walkthrough
  or handed over to participants at any step.
- A reset to the seeded state between sessions (the saved chain state from step 3).

**Instrumentation for the study**

- A log of every action taken in a session: role, action, outcome, time.
- Rejected actions recorded with the contract's reason, since what the system refuses is part of what is
  being evaluated.
- An export per session for analysis.

## Order and dependencies

- Step 5 is built on variant A and depends only on step 3.
- A simulation with decision rules per role builds on the role scripts of step 5: it replaces the fixed
  script, not the actions or the record.
- Mutation testing can run at any point and is best done before the contracts are frozen for the paper.

## Open decisions

1. **Session set-up:** one shared screen or one laptop per role.
2. **Zero-share units:** forbidden at present; confirm.
3. **Batching versus anchoring:** the default way a reader checks a label (Merkle proof, or on-chain
   current attestation). Needed before the attestation views in step 5.
4. **Which buildings get an IFC model** for the 3D component view.
5. **Whether the prototype stays local** or is also deployed to a public test network for remote sessions.

## What the paper can draw on

| Evidence | From |
|---|---|
| Flaws found, reproduced and fixed | Step 1 |
| Properties holding under fuzzing and symbolic proof | Step 2 |
| The chain reproduces the registry for a real month; gas per strategy | Step 3 |
| Comparison of three structural designs on the same scenarios | Step 4 |
| Stakeholder sessions with the prototype | Step 5 |
