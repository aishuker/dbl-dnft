# Web prototype

A map of the 329 buildings on a local chain, a role switcher, and scenarios in which each role is played by a
person or by its script. Research prototype for stakeholder sessions; variant A of the contracts.

New here? Start with the step-by-step [GUIDE.md](GUIDE.md).

## Start

```bash
scripts/prototype.sh          # chain with the seeded neighbourhood (1 Nov 2026) + app at http://localhost:5173
scripts/prototype.sh --lan    # also reachable from other laptops: http://<this-computer>:5173/?role=notary
```

Needs Foundry and Node. The first start builds the chain state if it is missing (about 2 minutes).

## How a session works

- **Roles.** The 20 local accounts are the registry, notary, assessor, municipality, surveyor, reclaim company,
  court, bank, manufacturer, an owners' association, a housing association and eight private owners. One screen
  can switch between them; with `--lan` each laptop takes one (`?role=<key>`).
- **Actions.** Each role sees its own actions. "Show every action" lets anyone try any action; the contracts
  decide, and a refusal is shown with its reason in plain words.
- **Scenarios.** S1, S1-paid, S2 and S3 pick their buildings and people from the current state. Per role you
  choose *Person* or *Script*, and can change it at every step. A person's step can be handed to the script
  ("Let the script do it") and a scripted role can be taken over.
- **Clock.** The date in the top bar moves the chain's time forward: labels expire and deadlines pass without
  any transaction.
- **New session.** Returns the chain to the seeded state and starts a new record.

## The session record

Every session writes `app/sessions/<id>.jsonl` (not in Git), one line per event:

| `type` | What it records |
|---|---|
| `action` | Role, action, parameters, person or script, outcome, gas, time to result; for a refusal the contract's error and its plain reason |
| `ui` | What was looked at: role switches, buildings and units selected, tabs, colour mode, forms opened |
| `script` | Scenario start, each step's result, who was waited for, checks |
| `time`, `session` | Clock moves, session start |
| `store` | The documents and texts behind the hashes and CIDs used in the session |

The Session menu exports the same record as CSV or JSONL.

## Simulation

```bash
cd app && npm run sim -- all        # or S1 | S1-paid | S2 | S3; add --keep to leave the result on the chain
```

Runs the scenarios with every role scripted, through the same action catalogue, and writes the same record.
The chain is put back afterwards.

## Structure

| Path | Content |
|---|---|
| `src/core/actions.ts` | The action catalogue: every action once, with what the contracts check. Buttons and scripts both call `perform()` |
| `src/core/scenarios.ts` | S1–S3 as steps per role, cast from the seeded data |
| `src/core/runner.ts` | Runs a scenario: carries out scripted steps, waits for people |
| `src/core/world.ts` | State folded from the chain's events, plus the passports |
| `src/core/chain.ts` | Accounts, sending, refusals in plain words |
| `src/app`, `src/ui` | Browser state and screens (React, MapLibre, deck.gl) |
| `server/sink.ts` | Session record on disk, shared by all browsers |
| `sim/run.ts` | Headless runs |
| `public/neighbourhood/` | Footprints (3DBAG, CC BY 4.0), index and passports; built by `python -m replay.appdata` in `analysis/` |

`src/core` has no browser code. A simulation with its own decision rules replaces the fixed script in
`runner.ts`; actions and record stay as they are.

## Limits

- Local chain with unlocked accounts only; no wallets, no real identities.
- The scenario runs in the browser that started it; if that tab closes, the scenario stops.
- Documents are kept in the session record, not on IPFS.
- 4 of the 329 buildings have no shape in 3DBAG and are not on the map.
- Buildings are extruded footprints. There is no IFC component view yet.
- The basemap needs internet; without it the buildings show on a plain background.
