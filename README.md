# PoisonGuard

**An address-poisoning guard that runs on its own.** PoisonGuard watches a wallet on Ethereum, learns who it really pays, and when a lookalike address shows up in its history, it blocks that address in the wallet's vault before anyone copies it.

Built for the Reactive Omni Buildathon, *Set It and Forget It* track.

## The problem

Address poisoning is a scam that needs no hack, only a moment of habit.

1. You pay a friend, say `0x6C57 99aA…DD7E 23e8`.
2. An attacker generates an address with the same first and last characters: `0x6C57 d485…793D 23e8`.
3. The attacker puts that address into your transaction history. The cheapest way is a zero-value `transferFrom(you, attacker, 0)` on almost any ERC-20 token: it needs no allowance, and your history now shows "you sent 0 to 0x6C57…23e8".
4. Next time you pay your friend, you copy the "recent recipient" from your history. Wallets shorten addresses to the first and last few characters, so the two look the same. The money goes to the attacker.

Wallet warnings run in one app and only when you look. PoisonGuard runs on-chain, all the time, and it stops the payment rather than warning about it.

## How it works

PoisonGuard is two contracts and one rule.

- **`PoisonGuardReactive`** runs on Reactive Network. It subscribes to every ERC-20 `Transfer` into and out of the wallet, on any token, plus a `ContactAdded` event the owner can emit.
  - An outgoing transfer with value > 0 to an address it has not seen: that is a real **contact**.
  - An address that shares the first 4 and last 4 hex characters with a contact but is not that contact: that is a **lookalike**.
  - When a lookalike sends you tokens, appears in a zero-value "you sent" entry, or receives a payment, PoisonGuard asks Reactive Network for a callback to the vault.
- **`SafeSend`** is the wallet vault on the origin chain. It accepts flags only from Reactive's callback proxy, and only when they come from the one PoisonGuard contract it was deployed with. `pay()` reverts with `PoisonedAddress(suspect, lookalikeOf)` for any flagged address.

Nothing runs off-chain. No bot, no server, no keeper: once deployed and configured, PoisonGuard reacts to the chain by itself.

```mermaid
flowchart LR
    subgraph Sepolia["Ethereum Sepolia (origin and destination)"]
        Owner([Owner]) -->|pay token, friend| Vault[SafeSend vault]
        Attacker([Attacker 0x6C57…23e8]) -->|transferFrom vault, attacker, 0| Token[Any ERC-20]
        Vault -->|Transfer| Token
        Proxy[Reactive callback proxy] -->|flag suspect| Vault
    end
    subgraph Reactive["Reactive Network (Lasna)"]
        Guard[PoisonGuardReactive<br/>contacts + lookalike rule]
    end
    Token -.->|Transfer logs to or from the vault| Guard
    Vault -.->|ContactAdded logs| Guard
    Guard -.->|callback request| Proxy
```

```mermaid
sequenceDiagram
    participant O as Owner
    participant V as SafeSend (Sepolia)
    participant T as tUSD (Sepolia)
    participant G as PoisonGuard (Lasna)
    participant A as Attacker
    O->>V: pay(tUSD, friend, 100)
    V->>T: transfer(friend, 100)
    T-->>G: Transfer(vault → friend, 100)
    Note over G: learns friend as a contact
    A->>T: transferFrom(vault, attacker, 0)
    T-->>G: Transfer(vault → attacker, 0)
    Note over G: attacker shares friend's first and last 4 chars<br/>→ ZeroValueSpoof
    G-->>V: callback flag(attacker, friend, reason 2)
    O->>V: pay(tUSD, attacker, 100)
    V--xO: revert PoisonedAddress(attacker, friend)
```

### Detection rules

| Event seen | Condition | Result |
|---|---|---|
| Vault sends value > 0 to an address | address is not a lookalike | learned as a contact (up to 64) |
| Owner calls `SafeSend.addContact(a)` | | `a` learned as a contact |
| Vault "sends" 0 to an address | address is a lookalike of a contact | flagged, reason 2 `ZeroValueSpoof` |
| Address sends tokens to the vault | sender is a lookalike and not a contact | flagged, reason 1 `LookalikeSender` |
| Vault sends value > 0 to an address | address is a lookalike of a contact | flagged, reason 3 `LookalikePayment`, so it can't happen twice |

The match length is set at configuration (`prefixChars`, `suffixChars`; 4 and 4 in the demo). The owner can clear a false positive with `SafeSend.unflag(a)`.

## Live demo (Ethereum Sepolia + Lasna)

| Contract | Chain | Address |
|---|---|---|
| PoisonGuardReactive | Lasna (5318007) | [`0x8E56d16B914562A02eF77d13F476B67c4aA6Db52`](https://lasna.reactscan.net/address/0x8E56d16B914562A02eF77d13F476B67c4aA6Db52) |
| SafeSend vault | Sepolia (11155111) | [`0x8c08FB8A754165BD8B9d2DDea34358FB48f1d420`](https://sepolia.etherscan.io/address/0x8c08FB8A754165BD8B9d2DDea34358FB48f1d420) |
| TestUSD | Sepolia | [`0x4D559ae9Af0e84C0fcC4570a55f849bF86F740f6`](https://sepolia.etherscan.io/address/0x4D559ae9Af0e84C0fcC4570a55f849bF86F740f6) |

Friend `0x6C5799aA7c2BA0D7b284B4A71ac03738DD7E23e8`, attacker `0x6C57d485Cfe7dD69e00d1c71BC348Aff793D23e8`.

| Step | Chain | Transaction |
|---|---|---|
| 1. Owner pays the friend 100 tUSD from the vault | Sepolia | [0x6230205a…](https://sepolia.etherscan.io/tx/0x6230205a5242d9601153518e2c260ede1235c4709325c9df1e8e9cf30bb23e1a) |
| PoisonGuard learns the friend (`ContactLearned`) | Lasna | [0x2479973e…](https://lasna.reactscan.net/tx/0x2479973ef8639ecb56837e96d592c739c927b8f583fb06ead1d3bce22a84deb0) |
| 2. Attacker calls `transferFrom(vault, attacker, 0)` | Sepolia | [0x53ccea4b…](https://sepolia.etherscan.io/tx/0x53ccea4bce5eaaaa8860b2acf9ea24a960acd36ae3e0ebac1c2b9822cff04627) |
| PoisonGuard detects it (`PoisonDetected`, ZeroValueSpoof) and requests a callback | Lasna | [0xa0551aab…](https://lasna.reactscan.net/tx/0xa0551aab72b6af8c523a295cc8d478be6bb70a25506e031281967f2dd4e5e86a) |
| 3. The callback flags the attacker in the vault (`Flagged`) | Sepolia | [0x620177e2…](https://sepolia.etherscan.io/tx/0x620177e2a6f6b9ef73866599cf246482f639c55f22c5d523937efcd2e237352c) |
| 4. Owner tries to pay the lookalike: reverts with `PoisonedAddress` | Sepolia | [0xf629b633…](https://sepolia.etherscan.io/tx/0xf629b633f39ddcff664e9c84d7d69164bd618bccb08de2044b5fc54571b79904) |

The friend and the attacker were made with a birthday search over random keys: about 116,000 keys give two addresses that share their first 4 and last 4 hex characters, in seconds on a laptop. That is how cheap the attack is.

## Run it

Requires [Foundry](https://book.getfoundry.sh/).

```bash
git clone --recursive https://github.com/Emart29/poisonguard
cd poisonguard
forge test
```

The tests replay origin-chain logs into `react()` through a mock system contract and deliver the callbacks to the vault, covering each rule above, the access checks on both contracts and a fuzz test of the lookalike match.

### Deploy your own

You need Sepolia ETH and Lasna lREACT on one key (send Sepolia ETH to Reactive's faucet contract `0x9b9BB25f1A81078C544C829c5EB7822d747Cf434` to get lREACT at 1:100).

```bash
OWNER_KEY=0x... bash script/deploy.sh
OWNER_KEY=0x... ATTACKER_KEY=0x... FRIEND=0x... bash script/demo.sh
```

`deploy.sh` deploys the reactive contract on Lasna first, then the token and the vault on Sepolia (the vault needs the reactive contract's address to authenticate callbacks), then calls `configure` and writes `deployments/sepolia-lasna.env`. `demo.sh` runs the four steps above and waits for the callback.

## Notes from building it

- **Callbacks are billed to the destination and need gas headroom.** The vault funds its own callbacks from the ETH it holds (`coverDebt()` settles any debt). Our first callback ran out of gas at a 300k limit on Sepolia, so `flag()` now writes a single storage slot and the guard requests 1,000,000 gas.
- **The first payload argument is the reactive contract's address.** Reactive Network overwrites it, and `SafeSend` checks it with `onlyCallbackSender`, so a flag can only come from this PoisonGuard instance.
- **Subscriptions use a wildcard contract.** `address(0)` with a fixed `topic0` and the wallet in `topic1` or `topic2` covers every ERC-20 the wallet touches, including tokens that don't exist yet.

## Limits

- Contacts are learned from this vault's own payments (and `addContact`). Payments made from other wallets don't teach it anything.
- The rule compares the first and last N hex characters. An attacker who matches more characters than N still matches; one who matches fewer is not flagged. Raising N costs nothing on-chain.
- The vault guards only its own `pay()`. Funds held directly in an ordinary wallet aren't protected.

## Layout

```
src/PoisonGuardReactive.sol   reactive contract: subscriptions, contact learning, lookalike rule, callbacks
src/SafeSend.sol              vault on the origin chain: flags, PoisonedAddress check, owner actions
src/TestUSD.sol               demo ERC-20 (zero-value transferFrom needs no allowance, like most tokens)
test/PoisonGuard.t.sol        Foundry tests
script/deploy.sh, demo.sh     deployment and live demo
deployments/                  live addresses and the demo run
```

## License

MIT
