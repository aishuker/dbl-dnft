"""Seeds a freshly deployed local chain with the neighbourhood as it was on 1 October 2026 (passports v1):
one token per building and per dwelling unit, and one attestation per current energy label.

    python -m replay.seed            (from analysis/, after scripts/local_chain.sh has deployed the contracts)
"""
import hashlib, json, sys

from .chain import (Chain, KIND_ENERGY_LABEL, N_PRIVATE_OWNERS, RESULTS, building_id, cid_of, label_hash,
                    load_passports, unit_doc, unit_id, valid_until_ts)


def owner_of_building(chain: Chain, passport: dict) -> str:
    if len(passport["verblijfsobjecten"]) == 1:                      # a house: one owner for building and unit
        return owner_of_unit(chain, passport, passport["verblijfsobjecten"][0])
    return chain.actor["owners_association"]


def owner_of_unit(chain: Chain, passport: dict, unit: dict) -> str:
    """Synthetic and repeatable: in buildings with several units, about 40 % of the units belong to the
    housing association, the others to one of the private owners."""
    h = int.from_bytes(hashlib.sha256(unit["vbo_id"].encode()).digest()[:8], "big")
    if len(passport["verblijfsobjecten"]) > 1 and h % 10 < 4:
        return chain.actor["housing_association"]
    return chain.private_owners[(h // 10) % N_PRIVATE_OWNERS]


def grant_roles(chain: Chain):
    c, a, admin = chain.c, chain.actor, chain.actor["admin"]
    grants = [("PropertyRegistry", "ORACLE_ROLE", "oracle"), ("PropertyRegistry", "NOTARY_ROLE", "notary"),
              ("SaleEscrow", "NOTARY_ROLE", "notary"), ("AttestationHub", "ASSESSOR_ROLE", "assessor"),
              ("AttestationHub", "MUNICIPALITY_ROLE", "municipality"), ("AttestationHub", "RECLAIMER_ROLE", "reclaimer"),
              ("Composition", "INVENTORY_ROLE", "surveyor"), ("GovernanceModule", "LEGAL_AUTHORITY_ROLE", "court"),
              ("MockEMT", "ISSUER_ROLE", "bank"), ("ComponentToken", "MINTER_ROLE", "manufacturer")]
    for contract, role, who in grants:
        role_id = getattr(c[contract].functions, role)().call()
        chain.send(c[contract].functions.grantRole(role_id, a[who]), admin, "seed: grant role")


def seed(chain: Chain, verbose: bool = True) -> dict:
    v1, v2 = load_passports()
    reg, hub = chain.c["PropertyRegistry"], chain.c["AttestationHub"]
    if reg.functions.balanceOf(chain.actor["owners_association"]).call() != 0:
        raise SystemExit("this chain is already seeded")
    grant_roles(chain)
    oracle, assessor = chain.actor["oracle"], chain.actor["assessor"]

    labels = 0
    for i, (p1, p2) in enumerate(zip(v1, v2), 1):
        pand = p1["pand_id"]
        chain.send(reg.functions.mintBuilding(owner_of_building(chain, p1), pand, cid_of(p1)), oracle,
                   "seed: mint building")
        for u1, u2 in zip(p1["verblijfsobjecten"], p2["verblijfsobjecten"]):
            chain.send(reg.functions.mintUnit(owner_of_unit(chain, p1, u1), u1["vbo_id"], building_id(pand),
                                              int(u1["oppervlakte"]), cid_of(unit_doc(pand, u1))),
                       oracle, "seed: mint unit")
            # v2 repeats every v1 label in the same position and adds its end of validity
            for l1, l2 in zip(u1["labels"], u2["labels"]):
                assert l1["Registratiedatum"] == l2["Registratiedatum"] and l1["source"] == l2["source"]
                if l1["is_current"]:
                    chain.send(hub.functions.attest(unit_id(u1["vbo_id"]), KIND_ENERGY_LABEL, label_hash(l1),
                                                    valid_until_ts(l2["valid_until"]), "", ""),
                               assessor, "seed: attest current label")
                    labels += 1
        if verbose and (i % 20 == 0 or i == len(v1)):
            print(f"  seeded {i}/{len(v1)} buildings", end="\r", file=sys.stderr)
    if verbose:
        print(file=sys.stderr)

    report = {"buildings": len(v1), "units": sum(len(p["verblijfsobjecten"]) for p in v1), "labels": labels,
              "gas": {k: {"transactions": n, "gas": g} for k, (n, g) in chain.gas.items()}}
    return report


if __name__ == "__main__":
    report = seed(Chain(*sys.argv[1:2]))
    (RESULTS / "onchain_seed.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
