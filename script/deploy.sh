#!/usr/bin/env bash
# Deploys PoisonGuard: the reactive contract on Lasna, then TestUSD and the SafeSend vault on
# Ethereum Sepolia, then points the reactive contract at the vault.
#
#   OWNER_KEY=0x... bash script/deploy.sh
#
# Writes the addresses to deployments/sepolia-lasna.env.
set -euo pipefail

: "${OWNER_KEY:?set OWNER_KEY to the deployer private key}"
ORIGIN_RPC="${ORIGIN_RPC:-https://ethereum-sepolia-rpc.publicnode.com}"
REACTIVE_RPC="${REACTIVE_RPC:-https://lasna-rpc.rnk.dev/}"
ORIGIN_CHAIN_ID=11155111
CALLBACK_PROXY=0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4   # Reactive callback proxy on Ethereum Sepolia
GUARD_FUNDING="${GUARD_FUNDING:-0.5ether}"                   # lREACT for reactive transactions
VAULT_FUNDING="${VAULT_FUNDING:-0.005ether}"                 # Sepolia ETH for callback fees
PREFIX_CHARS="${PREFIX_CHARS:-4}"
SUFFIX_CHARS="${SUFFIX_CHARS:-4}"
OUT=deployments/sepolia-lasna.env

created() { sed -n 's/^Deployed to: //p'; }
# Public RPCs are load-balanced; give the next node time to see the last nonce.
settle() { sleep "${SETTLE_SECONDS:-15}"; }

echo "1/4 PoisonGuardReactive on Lasna"
GUARD=$(forge create --broadcast --rpc-url "$REACTIVE_RPC" --private-key "$OWNER_KEY" \
  --value "$GUARD_FUNDING" src/PoisonGuardReactive.sol:PoisonGuardReactive | created)
echo "    $GUARD"

echo "2/4 TestUSD on Sepolia"
TOKEN=$(forge create --broadcast --rpc-url "$ORIGIN_RPC" --private-key "$OWNER_KEY" \
  src/TestUSD.sol:TestUSD | created)
echo "    $TOKEN"

settle
echo "3/4 SafeSend vault on Sepolia"
VAULT=$(forge create --broadcast --rpc-url "$ORIGIN_RPC" --private-key "$OWNER_KEY" \
  --value "$VAULT_FUNDING" src/SafeSend.sol:SafeSend --constructor-args "$CALLBACK_PROXY" "$GUARD" | created)
echo "    $VAULT"

echo "4/4 configure the guard to watch the vault"
cast send --rpc-url "$REACTIVE_RPC" --private-key "$OWNER_KEY" "$GUARD" \
  "configure(uint256,address,address,uint8,uint8)" "$ORIGIN_CHAIN_ID" "$VAULT" "$VAULT" "$PREFIX_CHARS" "$SUFFIX_CHARS" >/dev/null
settle
cast send --rpc-url "$ORIGIN_RPC" --private-key "$OWNER_KEY" "$TOKEN" "mint(address,uint256)" "$VAULT" 1000000000 >/dev/null

mkdir -p deployments
cat > "$OUT" <<EOF
ORIGIN_CHAIN_ID=$ORIGIN_CHAIN_ID
GUARD=$GUARD
TOKEN=$TOKEN
VAULT=$VAULT
CALLBACK_PROXY=$CALLBACK_PROXY
EOF
echo "Saved $OUT"
