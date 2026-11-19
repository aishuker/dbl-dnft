"""Shared helpers for the local-chain scripts: connection, contracts, accounts, hashes, Merkle trees, time."""
import base64, hashlib, json
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

from eth_abi import encode
from web3 import Web3

ROOT      = Path(__file__).resolve().parents[2]
OUT       = ROOT / "contracts" / "out"
DEPLOY    = ROOT / "contracts" / "deployments"
NBH       = ROOT / "analysis" / "results" / "neighbourhood"
RESULTS   = ROOT / "analysis" / "results"
V1_FILE   = NBH / "Zuidwestkwadrant-Zuid_passports.json"
V2_FILE   = NBH / "Zuidwestkwadrant-Zuid_passports_v2_20261101.json"

CONTRACTS = ["PropertyRegistry", "AttestationHub", "ComponentToken", "Composition", "GovernanceModule",
             "SaleEscrow", "MockEMT"]

# Roles of the local test accounts (anvil --accounts 20). Ownership is synthetic: the registries used here
# do not say who owns a building.
ACTORS = ["admin", "oracle", "notary", "assessor", "municipality", "surveyor", "reclaimer", "court", "bank",
          "manufacturer", "owners_association", "housing_association"]
N_PRIVATE_OWNERS = 8                                    # accounts 12..19

GENESIS = "20260930"                                    # chain time starts here; the first event is of 30 Sep
AS_OF   = "20261101"                                    # date of passports v2


def keccak(data: bytes) -> bytes:
    return Web3.keccak(data)


def ts(yyyymmdd: str, hour: int = 0) -> int:
    """UTC timestamp of a registry date."""
    return int(datetime.strptime(yyyymmdd, "%Y%m%d").replace(hour=hour, tzinfo=timezone.utc).timestamp())


def valid_until_ts(yyyymmdd: str) -> int:
    """A label is valid up to and including its last day: on-chain validity ends at the next midnight (UTC)."""
    return ts(yyyymmdd) + 86400


# ---------------------------------------------------------------- identifiers and hashes
def building_id(pand_id: str) -> int:
    return int.from_bytes(keccak(b"BAG:pand:" + pand_id.encode()), "big")


def unit_id(vbo_id: str) -> int:
    return int.from_bytes(keccak(b"BAG:vbo:" + vbo_id.encode()), "big")


def canonical(obj) -> bytes:
    """Same canonical JSON as the notebooks use for version hashes."""
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def cid_of(obj) -> str:
    """CIDv1 (raw codec, sha2-256, base32) of the canonical JSON: what `ipfs add --cid-version 1 --raw-leaves`
    gives for a file of this size, computed here without an IPFS node."""
    digest = hashlib.sha256(canonical(obj)).digest()
    return "b" + base64.b32encode(bytes([0x01, 0x55, 0x12, 0x20]) + digest).decode().lower().rstrip("=")


KIND_ENERGY_LABEL = keccak(b"ENERGY_LABEL")


def label_hash(label: dict) -> bytes:
    """dataHash of an energy-label attestation: class, registration date, inspection date."""
    return keccak(encode(["string", "uint32", "uint32"],
                         [label["Energieklasse"], int(label["Registratiedatum"]), int(label["Opnamedatum"])]))


def leaf_of(token_id: int, kind: bytes, data_hash: bytes, valid_until: int) -> bytes:
    """AttestationHub.leafOf"""
    return keccak(keccak(encode(["uint256", "bytes32", "bytes32", "uint64"], [token_id, kind, data_hash, valid_until])))


class MerkleTree:
    """Sorted-pair keccak tree, verifiable with OpenZeppelin's MerkleProof. An odd node moves up unchanged."""

    def __init__(self, leaves: list[bytes]):
        self.layers = [list(leaves)]
        while len(self.layers[-1]) > 1:
            cur, nxt = self.layers[-1], []
            for i in range(0, len(cur), 2):
                nxt.append(cur[i] if i + 1 == len(cur) else keccak(b"".join(sorted((cur[i], cur[i + 1])))))
            self.layers.append(nxt)

    @property
    def root(self) -> bytes:
        return self.layers[-1][0]

    def proof(self, index: int) -> list[bytes]:
        out = []
        for layer in self.layers[:-1]:
            sibling = index ^ 1
            if sibling < len(layer):
                out.append(layer[sibling])
            index //= 2
        return out


# ---------------------------------------------------------------- chain access
class Chain:
    def __init__(self, rpc: str = "http://127.0.0.1:8545"):
        self.w3 = Web3(Web3.HTTPProvider(rpc, request_kwargs={"timeout": 120}))
        if not self.w3.is_connected():
            raise SystemExit(f"no chain at {rpc}: start one with scripts/local_chain.sh")
        chain_id = self.w3.eth.chain_id
        addresses = json.loads((DEPLOY / f"{chain_id}.json").read_text())
        self.c = {}
        for name in CONTRACTS:
            abi = json.loads((OUT / f"{name}.sol" / f"{name}.json").read_text())["abi"]
            self.c[name] = self.w3.eth.contract(address=Web3.to_checksum_address(addresses[name]), abi=abi)
        accounts = self.w3.eth.accounts
        if len(accounts) < len(ACTORS) + N_PRIVATE_OWNERS:
            raise SystemExit("the chain needs 20 unlocked accounts (anvil --accounts 20)")
        self.actor = dict(zip(ACTORS, accounts))
        self.private_owners = accounts[len(ACTORS):len(ACTORS) + N_PRIVATE_OWNERS]
        self.gas = defaultdict(lambda: [0, 0])          # label -> [transactions, gas]

    def send(self, fn, sender: str, label: str, gas: int = 3_000_000):
        tx = fn.transact({"from": sender, "gas": gas, "gasPrice": 2_000_000_000})
        receipt = self.w3.eth.wait_for_transaction_receipt(tx, poll_latency=0.01)
        if receipt.status != 1:
            try:
                fn.call({"from": sender})
                reason = "out of gas?"
            except Exception as e:                      # the call repeats the revert and gives its reason
                reason = repr(e)
            raise RuntimeError(f"{label} failed: {reason}")
        self.gas[label][0] += 1
        self.gas[label][1] += receipt.gasUsed
        return receipt

    # anvil time control
    def next_block_at(self, timestamp: int):
        self.w3.provider.make_request("evm_setNextBlockTimestamp", [timestamp])

    def mine_at(self, timestamp: int):
        self.next_block_at(timestamp)
        self.w3.provider.make_request("evm_mine", [])

    def now(self) -> int:
        return self.w3.eth.get_block("latest").timestamp

    def snapshot(self) -> str:
        return self.w3.provider.make_request("evm_snapshot", [])["result"]

    def revert(self, snapshot_id: str):
        assert self.w3.provider.make_request("evm_revert", [snapshot_id])["result"]


# ---------------------------------------------------------------- data
def load_passports():
    v1 = json.loads(V1_FILE.read_text(encoding="utf-8"))
    v2 = json.loads(V2_FILE.read_text(encoding="utf-8"))
    assert [p["pand_id"] for p in v1] == [p["pand_id"] for p in v2]
    return v1, v2


def unit_doc(pand_id: str, unit: dict) -> dict:
    """Metadata of a unit token: the BAG facts. Labels live in the building passport and in attestations."""
    return {"pand_id": pand_id, "vbo_id": unit["vbo_id"], "gebruiksdoel": unit["gebruiksdoel"],
            "oppervlakte": unit["oppervlakte"]}
