#!/usr/bin/env bash
# Repeatable local-fork rehearsal of the frozen mainnet deploy script.
# Broadcasts only to a local anvil fork. Never uses a public network.
# Uses anvil default accounts only. Does not read or print private keys.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

FORK_URL="${FORK_URL:-https://bsc-mainnet.public.blastapi.io}"
RPC_URL="${RPC_URL:-http://127.0.0.1:8546}"
ANVIL_PORT="${ANVIL_PORT:-8546}"

# Anvil default accounts (public addresses only).
export DEPLOYER="${DEPLOYER:-0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266}"
export TIDESEAL_OPS_VAULT="${TIDESEAL_OPS_VAULT:-0x70997970C51812dc3A010C7d01b50e0d17dc79C8}"
export TIDESEAL_BOUNTY_VAULT="${TIDESEAL_BOUNTY_VAULT:-0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC}"
export TIDESEAL_COMMUNITY_VAULT="${TIDESEAL_COMMUNITY_VAULT:-0x90F79bf6EB2c4f870365E785982E1f101E93b906}"
export TIDESEAL_FOUNDER="${TIDESEAL_FOUNDER:-0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65}"

if ! cast chain-id --rpc-url "$RPC_URL" >/dev/null 2>&1; then
  echo "starting anvil fork of BSC mainnet on port $ANVIL_PORT"
  anvil --fork-url "$FORK_URL" --chain-id 56 --gas-limit 140000000 --port "$ANVIL_PORT" --block-time 1 >/tmp/tideseal-anvil-fork.log 2>&1 &
  echo $! >/tmp/tideseal-anvil-fork.pid
  for _ in $(seq 1 30); do
    if cast chain-id --rpc-url "$RPC_URL" >/dev/null 2>&1; then
      break
    fi
    sleep 1
  done
fi

CHAIN_ID="$(cast chain-id --rpc-url "$RPC_URL")"
if [ "$CHAIN_ID" != "56" ]; then
  echo "expected local fork chain id 56, got $CHAIN_ID" >&2
  exit 1
fi

echo "dry-run frozen script"
forge script script/Deploy.s.sol:Deploy --rpc-url "$RPC_URL" --sender "$DEPLOYER"

echo "broadcast frozen script to local fork only"
forge script script/Deploy.s.sol:Deploy --rpc-url "$RPC_URL" --sender "$DEPLOYER" --unlocked --broadcast --slow

BOOT="$(jq -r '.transactions[] | select(.contractName=="Bootstrap") | .contractAddress' broadcast/Deploy.s.sol/56/run-latest.json | head -1)"
HELPER="$(jq -r '.transactions[] | select(.contractName=="BurnEngineDeployer") | .contractAddress' broadcast/Deploy.s.sol/56/run-latest.json | head -1)"

echo "read-only verify"
forge script script/Deploy.s.sol:Deploy \
  --sig "verify(address,address,address,address,address,address)" \
  "$BOOT" "$HELPER" \
  "$TIDESEAL_OPS_VAULT" "$TIDESEAL_BOUNTY_VAULT" "$TIDESEAL_COMMUNITY_VAULT" "$TIDESEAL_FOUNDER" \
  --rpc-url "$RPC_URL"

echo "gas used per broadcast tx"
python3 - "$RPC_URL" <<'PY'
import json, subprocess, sys
rpc = sys.argv[1]
data = json.load(open("broadcast/Deploy.s.sol/56/run-latest.json"))
total = 0
for i, tx in enumerate(data["transactions"], 1):
    rec = json.loads(subprocess.check_output(["cast", "receipt", tx["hash"], "--rpc-url", rpc, "--json"]))
    gas = int(rec["gasUsed"], 16)
    total += gas
    print(f"tx{i} {tx.get('contractName') or tx.get('function')} status={rec['status']} gasUsed={gas} hash={tx['hash']}")
print(f"total {total}")
PY

echo "fork rehearsal broadcast and verify completed"
