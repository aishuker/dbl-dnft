# Running the prototype: a guide for first-time users

This guide takes you from a fresh copy of the repository to a running session. No knowledge of the code or
of blockchains is needed. For how the app is built, see [README.md](README.md).

**What you get:** a web page showing a real Amsterdam neighbourhood (329 buildings) in 3D. You play a role,
such as notary, owner or municipality, and carry out actions on building records. Smart contracts on a
private test chain on your own computer decide what is allowed. Nothing leaves your machine and no real money
or identities are involved.

## 1. What you need

A Mac or Linux computer, about 2 GB of free disk space, and these four tools:

| Tool | Check it is there | Get it |
|---|---|---|
| Git | `git --version` | https://git-scm.com |
| Node.js 22 or newer | `node --version` | https://nodejs.org |
| Python 3.11 or newer | `python3 --version` | https://www.python.org |
| Foundry (gives `anvil`, `forge`, `cast`) | `anvil --version` | https://getfoundry.sh |

Internet is needed for the set-up, and during use only for the street map under the buildings.

## 2. Set up (once)

In a terminal:

```bash
git clone --recurse-submodules https://github.com/aishuker/dbl-dnft
cd dbl-dnft
git checkout prototype

python3 -m venv analysis/.venv
analysis/.venv/bin/pip install web3 requests
```

If you cloned without `--recurse-submodules`, run `git submodule update --init` inside the folder.

## 3. Start

```bash
scripts/prototype.sh
```

Then open **http://localhost:5173** in Chrome, Edge, Firefox or Safari.

- **The first start takes about 3 minutes.** It builds the contracts, puts all 329 buildings and 2,638
  dwellings on the test chain, and installs the app's packages. You see a progress counter.
- **Every later start takes a few seconds.**
- **To stop:** press `Ctrl-C` in the terminal. Nothing needs saving; the next start begins from the same
  state.

## 4. The screen

| Area | What it shows |
|---|---|
| **Top bar** | Map colouring (energy label, status, or what your role owns), the chain's date, the Session menu, and the role you are playing |
| **Left, top** | Scenarios |
| **Left, bottom** | The session record: who did what, and what the contracts answered |
| **Middle** | The map. Drag to move, scroll to zoom, right-drag to rotate. Click a building to select it |
| **Right, top** | The selected building or dwelling: record, units, attestations, components, decisions, sale |
| **Right, bottom** | What your current role can do |

## 5. First five minutes

1. **Click a building** with several units (the long blocks). The right panel opens.
2. **Open the Units tab** and click a unit owned by a person, for example Fleur.
3. **Switch role:** click "Playing Notary" at the top right and choose that owner.
4. **Try to hand the unit over:** under "What … can do", click *Transfer the property*, choose another person
   under "To", and click *Do this as …*. The contracts refuse, and the reason appears in red: a sale needs a
   notary.
5. **Do it properly:** switch to *Notary*, click *Open escrow for a sale* and name the buyer. Switch back to
   the owner and repeat the transfer. It now goes through, and the unit shows its new owner.

Both attempts are in the session record at the bottom left, the refusal in red.

To try actions that are not your role's, tick **show every action**. The contracts still decide.

## 6. Run a scenario

Scenarios are prepared stories that pick their own buildings and people.

| Scenario | Story |
|---|---|
| **S1** | An owner sells one apartment through the notary |
| **S1-paid** | The same sale with the payment on the chain |
| **S2** | A housing association sells units and loses its majority vote |
| **S3** | Demolition with one refusing owner, a court ruling, and reuse of a window elsewhere |

1. **Click a scenario** on the left. It lists the roles involved.
2. **Per role, choose *Person* or *Script*.** Leave everything on *Script* to watch the whole story. Set one
   or more roles to *Person* to play them yourself.
3. **Choose a speed** and click **Start**. The map flies to the building.
4. **When it is a person's turn,** the scenario waits and shows "Waiting for …":
   - *Switch to this role*, then *Open this step*: the form is filled in for you; click *Do this as …*.
   - *Let the script do it*: the script takes this one step.
   - *Skip*: leave the step out.
5. **Change who plays what** at any time with the link under the step list.

A scenario changes the chain. Before running another one, start a new session (next section).

## 7. Sessions and the record

- **New session:** *Session* menu → *New session (reset the chain)*. All buildings return to their starting
  state and a new, empty record begins. Do this before each participant group.
- **Export:** *Session* menu → *Export CSV* (one row per event, for a spreadsheet) or *Export full record*
  (JSONL, everything).
- **On disk:** each session is also saved automatically as `app/sessions/<date-time>_session.jsonl`. These
  files stay on your computer and are not uploaded to Git.
- **What is recorded:** every action with its role, outcome and timing; every refusal with its reason; and
  what was looked at (role switches, buildings selected, tabs opened). Tell participants this before a
  session.

## 8. The clock

Click the date in the top bar to move the chain's time forward by a day, a month, a year or ten years. Use
it to show what changes with time alone: after ten years every energy label has expired and the map turns
grey, without a single transaction. The clock only goes forward; a new session puts it back to 1 November 2026.

## 9. Several people, several laptops

```bash
scripts/prototype.sh --lan
```

The terminal prints a "Network" address such as `http://192.168.0.63:5173`. Other laptops on the same Wi-Fi
open that address; adding `?role=notary` (or `oracle`, `assessor`, `municipality`, `surveyor`, `reclaimer`,
`court`, `bank`, `manufacturer`, `owners_association`, `housing_association`, `owner_1` … `owner_8`) starts
them in that role. Everyone sees the same chain and the same session record.

This mode has not yet been tried with a second machine. Test it on your network before a session, or use
one shared screen and the role switcher.

## 10. Run everything without a browser

With `scripts/prototype.sh` running, in a second terminal:

```bash
cd app
npm run sim -- all
```

This plays all four scenarios with every role scripted, prints each step and its result, and puts the chain
back afterwards. Do not run it while a session with participants is in progress.

## 11. If something goes wrong

| What you see | What to do |
|---|---|
| "something already answers at http://127.0.0.1:8545" | An earlier run is still alive. Run `pkill anvil` and start again |
| "The prototype could not start" in the browser | The chain is not running. Start `scripts/prototype.sh` and reload the page |
| `anvil: command not found` | Foundry is not installed, or the terminal was opened before installing it. Open a new terminal |
| `No module named 'web3'` | Repeat the two `python3 -m venv` / `pip install` lines of section 2 |
| Buildings on a black background, no streets | No internet. The app works; only the street map is missing |
| A scenario says "no suitable building … in the current state" | Earlier actions used up the candidates. Start a new session |
| A scenario shows "The scenario stopped here" | A step did not go as scripted, usually because of something done by hand. *Try again*, *Skip*, or start a new session |
| The scenario stopped after closing a tab | The scenario runs in the tab that started it. Keep that tab open |
| Port 5173 is in use | Another app uses it. The terminal prints the address the app took instead |
| The page looks stuck after a reset | Reload the page |

To rebuild the starting state from scratch (rarely needed), delete `analysis/data/chain/state.json` and start
again; the 3-minute set-up repeats.

## 12. Good to know

- 4 of the 329 buildings have no shape in the source data and are not on the map.
- Owners are invented test accounts; the public registries used here do not say who owns a building.
- This is a research prototype. The contracts have not been audited.
