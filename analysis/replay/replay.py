"""Replays the October 2026 energy-label events of the neighbourhood on a seeded local chain and compares
the chain with passports v2 (the 1 November registry).

Two ways of writing the same 71 events are measured from the same starting state:
  per message  one batch of one label per registry message
  per day      one batch per day (the passports do not keep the certificate holder, so a day stands for
               "one holder, one day"; on the peak day the registry shows a single holder)
Each batch stores one Merkle root and moves the passport pointer of every building it touches.
After the per-day run every label is also made the unit's current attestation (anchorFromBatch).

    python -m replay.replay          (from analysis/, on a chain seeded with replay.seed)
"""
import copy, csv, json, sys
from collections import Counter

from web3.logs import DISCARD

from .chain import (AS_OF, Chain, KIND_ENERGY_LABEL, MerkleTree, RESULTS, building_id, cid_of, label_hash, leaf_of,
                    load_passports, ts, unit_id, valid_until_ts)

LABEL_KEYS = ("Registratiedatum", "Opnamedatum", "Energieklasse")


def october_events(v2):
    """The events the notebook added to passports v1, in registry order."""
    events = []
    for p in v2:
        kinds = {c["seq"]: c["type"] for c in p.get("changes", []) if c["type"] != "expired"}
        for u in p["verblijfsobjecten"]:
            for l in u["labels"]:
                if l["source"].startswith("mutation_seq_"):
                    seq = int(l["source"].rsplit("_", 1)[1])
                    events.append({"seq": seq, "pand": p["pand_id"], "vbo": u["vbo_id"], "label": l,
                                   "date": l["Registratiedatum"], "type": kinds[seq]})
    return sorted(events, key=lambda e: e["seq"])


class Passports:
    """Building passports while the events are applied; the last version of a building is its v2 passport."""

    def __init__(self, v1, v2, events):
        self.v2 = {p["pand_id"]: p for p in v2}
        self.doc = {p["pand_id"]: copy.deepcopy(p) for p in v1}
        self.cid = {pand: cid_of(doc) for pand, doc in self.doc.items()}
        self.todo = Counter(e["pand"] for e in events)

    def apply(self, group):
        """Applies a group of events; returns the pointer moves (tokenId, newCid, expectedCid)."""
        for e in group:
            unit = next(u for u in self.doc[e["pand"]]["verblijfsobjecten"] if u["vbo_id"] == e["vbo"])
            for l in unit["labels"]:
                l["is_current"] = False
            unit["labels"].append({**{k: e["label"][k] for k in LABEL_KEYS}, "is_current": True,
                                   "source": e["label"]["source"]})
            self.doc[e["pand"]]["as_of"] = e["date"]
            self.todo[e["pand"]] -= 1
        moves = []
        for pand in dict.fromkeys(e["pand"] for e in group):
            new = cid_of(self.v2[pand] if self.todo[pand] == 0 else self.doc[pand])
            moves.append((building_id(pand), new, self.cid[pand]))
            self.cid[pand] = new
        return moves


def write_batches(chain: Chain, v1, v2, events, groups, name):
    """One attestBatch per group. Returns the passports and, per event, its batch and Merkle proof."""
    hub, assessor = chain.c["AttestationHub"], chain.actor["assessor"]
    passports, placed = Passports(v1, v2, events), {}
    for group in groups:
        leaves = [leaf_of(unit_id(e["vbo"]), KIND_ENERGY_LABEL, label_hash(e["label"]),
                          valid_until_ts(e["label"]["valid_until"])) for e in group]
        tree, moves = MerkleTree(leaves), passports.apply(group)
        when = ts(group[0]["date"], hour=12)
        if when > chain.now():
            chain.next_block_at(when)
        receipt = chain.send(hub.functions.attestBatch(KIND_ENERGY_LABEL, tree.root, len(leaves), moves),
                             assessor, name, gas=25_000_000)
        batch_id = hub.events.BatchAttested().process_receipt(receipt, errors=DISCARD)[0]["args"]["batchId"]
        for i, e in enumerate(group):
            placed[e["seq"]] = (batch_id, tree.proof(i))
    return passports, placed


def anchor_all(chain: Chain, events, placed):
    hub = chain.c["AttestationHub"]
    for e in events:                                                # registry order: later labels supersede earlier
        batch_id, proof = placed[e["seq"]]
        chain.send(hub.functions.anchorFromBatch(batch_id, unit_id(e["vbo"]), label_hash(e["label"]),
                                                 valid_until_ts(e["label"]["valid_until"]), proof),
                   chain.actor["assessor"], "anchor label as current")


# ---------------------------------------------------------------- comparison with passports v2
def check_pointers(chain: Chain, v1, v2, events):
    """Buildings with events must point to their v2 passport; all others still to v1."""
    reg, touched = chain.c["PropertyRegistry"], {e["pand"] for e in events}
    wrong = 0
    for p1, p2 in zip(v1, v2):
        expected = cid_of(p2 if p1["pand_id"] in touched else p1)
        wrong += reg.functions.tokenURI(building_id(p1["pand_id"])).call() != "ipfs://" + expected
    return {"buildings": len(v1), "moved_to_v2": len(touched), "pointer_mismatches": wrong}


def check_proofs(chain: Chain, events, placed):
    hub = chain.c["AttestationHub"]
    ok = sum(hub.functions.isValidInBatch(placed[e["seq"]][0], unit_id(e["vbo"]), label_hash(e["label"]),
                                          valid_until_ts(e["label"]["valid_until"]), placed[e["seq"]][1]).call()
             for e in events)
    return {"events": len(events), "provable_in_batch": ok}


def check_units(chain: Chain, v2):
    """Per dwelling: does the chain's current label (and its validity today) equal the registry's?"""
    hub, out = chain.c["AttestationHub"], Counter()
    for p in v2:
        for u in p["verblijfsobjecten"]:
            current = [l for l in u["labels"] if l["is_current"]]
            uid = hub.functions.currentOf(unit_id(u["vbo_id"]), KIND_ENERGY_LABEL).call()
            out["units"] += 1
            if not current:
                out["match"] += uid == bytes(32)
                continue
            label, on_chain = current[0], None
            if uid != bytes(32):
                on_chain = hub.functions.getAttestation(uid).call()
            valid = uid != bytes(32) and hub.functions.isValid(uid).call()
            same = (on_chain is not None and on_chain[2] == label_hash(label)
                    and on_chain[5] == valid_until_ts(label["valid_until"]) and valid == (label["status"] == "valid"))
            out["match"] += same
            out["with_label"] += 1
            if on_chain is not None and not valid:
                out["expired_on_chain"] += 1
            if label["status"] == "expired":
                out["expired_in_registry"] += 1
            if on_chain is not None and on_chain[6] != bytes(32):
                out["supersede_an_earlier_label"] += 1
    out["mismatches"] = out["units"] - out["match"]
    return dict(out)


def take_gas(chain: Chain):
    gas = {k: {"transactions": n, "gas": g} for k, (n, g) in chain.gas.items()}
    chain.gas.clear()
    return gas


def main(rpc=None):
    chain = Chain(*([rpc] if rpc else []))
    v1, v2 = load_passports()
    events = october_events(v2)
    by_day = {}
    for e in events:
        by_day.setdefault(e["date"], []).append(e)
    result = {"events": len(events), "event_days": len(by_day), "buildings_with_events": len({e["pand"] for e in events}),
              "event_types": dict(Counter(e["type"] for e in events))}

    start = chain.snapshot()
    _, placed = write_batches(chain, v1, v2, events, [[e] for e in events], "batch per message")
    chain.mine_at(ts(AS_OF))
    result["per_message"] = {**check_pointers(chain, v1, v2, events), **check_proofs(chain, events, placed),
                             "gas": take_gas(chain)}
    chain.revert(start)

    _, placed = write_batches(chain, v1, v2, events, [by_day[d] for d in sorted(by_day)], "batch per day")
    chain.mine_at(ts(AS_OF))
    result["per_day"] = {**check_pointers(chain, v1, v2, events), **check_proofs(chain, events, placed),
                         "units_before_anchoring": check_units(chain, v2), "gas": take_gas(chain)}
    anchor_all(chain, events, placed)
    result["per_day_anchored"] = {**check_pointers(chain, v1, v2, events), "units": check_units(chain, v2),
                                  "gas": take_gas(chain)}
    result["expiry_transactions"] = 0                               # nothing was sent for the labels that expired

    (RESULTS / "onchain_replay.json").write_text(json.dumps(result, indent=2) + "\n")
    g = lambda part, key: result[part]["gas"][key]
    rows = [
        ("events", result["events"]),
        ("per_message_transactions", g("per_message", "batch per message")["transactions"]),
        ("per_message_gas", g("per_message", "batch per message")["gas"]),
        ("per_day_transactions", g("per_day", "batch per day")["transactions"]),
        ("per_day_gas", g("per_day", "batch per day")["gas"]),
        ("anchoring_transactions", g("per_day_anchored", "anchor label as current")["transactions"]),
        ("anchoring_gas", g("per_day_anchored", "anchor label as current")["gas"]),
        ("pointer_mismatches_per_message", result["per_message"]["pointer_mismatches"]),
        ("pointer_mismatches_per_day", result["per_day"]["pointer_mismatches"]),
        ("events_provable_in_batch", result["per_day"]["provable_in_batch"]),
        ("units_compared", result["per_day_anchored"]["units"]["units"]),
        ("unit_mismatches_before_anchoring", result["per_day"]["units_before_anchoring"]["mismatches"]),
        ("unit_mismatches_after_anchoring", result["per_day_anchored"]["units"]["mismatches"]),
        ("labels_expired_without_transaction", result["per_day_anchored"]["units"].get("expired_on_chain", 0)),
    ]
    with open(RESULTS / "onchain_replay_summary.csv", "w", newline="") as fh:
        csv.writer(fh).writerows([("", "value"), *rows])
    for k, v in rows:
        print(f"{k:42s}{v:>12,}")


if __name__ == "__main__":
    main(*sys.argv[1:2])
