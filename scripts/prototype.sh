#!/usr/bin/env bash
# Starts the web prototype: a local chain loaded with the seeded neighbourhood (state of 1 Nov 2026), and the app.
# The chain state is loaded, never saved: every start, and every "New session" in the app, begins from the same state.
#
#   scripts/prototype.sh [--lan]      --lan: also reachable from other computers on the network (one role per laptop)
#
# Needs analysis/data/chain/state.json; if it is missing it is built first (scripts/local_chain.sh --replay --exit, 2 min).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$ROOT/analysis/data/chain/state.json"
RPC=http://127.0.0.1:8545
HOST=127.0.0.1; VITE_ARGS=()
for a in "$@"; do case "$a" in --lan) HOST=0.0.0.0; VITE_ARGS=(--host);; *) echo "unknown option $a"; exit 1;; esac; done

if cast block-number --rpc-url $RPC >/dev/null 2>&1; then echo "something already answers at $RPC; stop it first"; exit 1; fi
[ -f "$STATE" ] || "$ROOT/scripts/local_chain.sh" --replay --exit

anvil --accounts 20 --gas-limit 30000000 --silent --prune-history --host "$HOST" --load-state "$STATE" &
ANVIL=$!
trap 'kill -INT $ANVIL 2>/dev/null; wait $ANVIL 2>/dev/null' EXIT
until cast block-number --rpc-url $RPC >/dev/null 2>&1; do sleep 0.2; done
# a loaded chain would continue at today's date; put its clock back to just after its last block
LAST=$(cast block latest --field timestamp --rpc-url $RPC)
cast rpc evm_setTime $((LAST + 60)) --rpc-url $RPC >/dev/null
cast rpc evm_mine --rpc-url $RPC >/dev/null
echo "chain ready at $RPC, clock at $(date -u -r $((LAST + 60)) '+%d %b %Y' 2>/dev/null || echo "$((LAST + 60))")"

cd "$ROOT/app"
[ -d node_modules ] || npm install --no-fund --no-audit
npx vite ${VITE_ARGS[@]+"${VITE_ARGS[@]}"}
