#!/usr/bin/env bash
# Starts a local chain (anvil) at 30 Sep 2026, deploys the contracts, seeds the neighbourhood (passports v1)
# and, with --replay, replays the October events and compares the chain with passports v2.
# The chain keeps running until Ctrl-C; its state is then saved to analysis/data/chain/state.json
# (start anvil with --load-state to reuse it).
#
#   scripts/local_chain.sh [--replay] [--exit]      --exit: stop the chain when the scripts are done
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY="$ROOT/analysis/.venv/bin/python"; [ -x "$PY" ] || PY=python3
RPC=http://127.0.0.1:8545
REPLAY=0; EXIT=0
for a in "$@"; do case "$a" in --replay) REPLAY=1;; --exit) EXIT=1;; *) echo "unknown option $a"; exit 1;; esac; done

mkdir -p "$ROOT/analysis/data/chain"
GENESIS=$(python3 -c "from datetime import datetime,timezone;print(int(datetime(2026,9,30,tzinfo=timezone.utc).timestamp()))")
# --prune-history: without it anvil writes the state of every block to ~/.foundry/anvil/tmp (gigabytes here)
anvil --accounts 20 --timestamp "$GENESIS" --gas-limit 30000000 --silent --prune-history \
      --dump-state "$ROOT/analysis/data/chain/state.json" &
ANVIL=$!
trap 'kill -INT $ANVIL 2>/dev/null; wait $ANVIL 2>/dev/null' EXIT
until cast block-number --rpc-url $RPC >/dev/null 2>&1; do sleep 0.2; done

ADMIN=$(cast rpc eth_accounts --rpc-url $RPC | python3 -c "import json,sys;print(json.load(sys.stdin)[0])")
(cd "$ROOT/contracts" && forge script script/Deploy.s.sol --rpc-url $RPC --broadcast --unlocked --sender "$ADMIN" >/dev/null)
echo "deployed: contracts/deployments/31337.json"

cd "$ROOT/analysis"
"$PY" -m replay.seed
[ $REPLAY = 1 ] && "$PY" -m replay.replay
[ $EXIT = 1 ] && exit 0
echo "chain running at $RPC (Ctrl-C to stop and save the state)"
wait $ANVIL
