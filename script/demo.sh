#!/usr/bin/env bash
# Live demo on Ethereum Sepolia + Lasna, using the addresses from script/deploy.sh.
#
#   OWNER_KEY=0x... ATTACKER_KEY=0x... FRIEND=0x... bash script/demo.sh
#
# 1. The owner pays a friend from the vault. PoisonGuard learns the friend as a contact.
# 2. The attacker, whose address shares the friend's first and last 4 hex characters, calls
#    transferFrom(vault, attacker, 0): no allowance needed, and the vault's history now shows
#    a fake "you sent 0 tUSD" to the lookalike.
# 3. PoisonGuard sees it on Lasna and sends a callback that flags the attacker in the vault.
# 4. The owner copies the "recent recipient" and tries to pay it. The vault refuses.
set -euo pipefail

: "${OWNER_KEY:?}" "${ATTACKER_KEY:?}" "${FRIEND:?}"
source deployments/sepolia-lasna.env
ORIGIN_RPC="${ORIGIN_RPC:-https://ethereum-sepolia-rpc.publicnode.com}"
REACTIVE_RPC="${REACTIVE_RPC:-https://lasna-rpc.rnk.dev/}"
ATTACKER=$(cast wallet address "$ATTACKER_KEY")
tx() { sleep "${SETTLE_SECONDS:-15}"; cast send --json "$@" | sed -n 's/.*"transactionHash":"\(0x[0-9a-f]*\)".*/\1/p'; }

echo "friend   $FRIEND"
echo "attacker $ATTACKER"

if [ "$(cast balance "$ATTACKER" --rpc-url "$ORIGIN_RPC")" -lt 1000000000000000 ]; then
  echo "0. fund the attacker with gas"
  echo "   tx $(tx --rpc-url "$ORIGIN_RPC" --private-key "$OWNER_KEY" "$ATTACKER" --value 0.002ether)"
fi

echo "1. owner pays the friend 100 tUSD from the vault"
echo "   tx $(tx --rpc-url "$ORIGIN_RPC" --private-key "$OWNER_KEY" "$VAULT" "pay(address,address,uint256)" "$TOKEN" "$FRIEND" 100000000)"
until [ "$(cast call "$GUARD" "trusted(address)(bool)" "$FRIEND" --rpc-url "$REACTIVE_RPC")" = true ]; do sleep 5; done
echo "   PoisonGuard learned the friend as a contact"

echo "2. attacker forges a zero-value transfer from the vault to the lookalike"
echo "   tx $(tx --rpc-url "$ORIGIN_RPC" --private-key "$ATTACKER_KEY" "$TOKEN" "transferFrom(address,address,uint256)" "$VAULT" "$ATTACKER" 0)"

echo "3. waiting for PoisonGuard's callback to flag the attacker on Sepolia"
for _ in $(seq 60); do
  [ "$(cast call "$VAULT" "isFlagged(address)(bool)" "$ATTACKER" --rpc-url "$ORIGIN_RPC")" = true ] && break
  sleep 10
done
[ "$(cast call "$VAULT" "isFlagged(address)(bool)" "$ATTACKER" --rpc-url "$ORIGIN_RPC")" = true ] || { echo "   no flag after 10 minutes"; exit 1; }
echo "   flagged: $(cast call "$VAULT" "flags(address)(address,uint8,uint64)" "$ATTACKER" --rpc-url "$ORIGIN_RPC" | tr '\n' ' ')"

echo "4. owner tries to pay the lookalike; the vault refuses"
echo "   tx $(tx --rpc-url "$ORIGIN_RPC" --private-key "$OWNER_KEY" --gas-limit 120000 "$VAULT" "pay(address,address,uint256)" "$TOKEN" "$ATTACKER" 100000000 || true)"
echo "   attacker tUSD balance: $(cast call "$TOKEN" "balanceOf(address)(uint256)" "$ATTACKER" --rpc-url "$ORIGIN_RPC")"
