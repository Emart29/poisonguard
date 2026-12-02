# Live demo run: Ethereum Sepolia + Reactive Lasna

Run with `bash script/demo.sh` against the contracts in `sepolia-lasna.env`.

| Contract | Chain | Address |
|---|---|---|
| PoisonGuardReactive | Lasna (5318007) | `0x8E56d16B914562A02eF77d13F476B67c4aA6Db52` |
| SafeSend vault | Sepolia (11155111) | `0x8c08FB8A754165BD8B9d2DDea34358FB48f1d420` |
| TestUSD | Sepolia | `0x4D559ae9Af0e84C0fcC4570a55f849bF86F740f6` |

Friend `0x6C5799aA7c2BA0D7b284B4A71ac03738DD7E23e8` and attacker
`0x6C57d485Cfe7dD69e00d1c71BC348Aff793D23e8` share the first and last 4 hex characters.

| Step | Chain | Transaction |
|---|---|---|
| 1. Owner pays the friend 100 tUSD from the vault | Sepolia | [0x6230205a…](https://sepolia.etherscan.io/tx/0x6230205a5242d9601153518e2c260ede1235c4709325c9df1e8e9cf30bb23e1a) |
| PoisonGuard learns the friend (`ContactLearned`) | Lasna | [0x2479973e…](https://lasna.reactscan.net/tx/0x2479973ef8639ecb56837e96d592c739c927b8f583fb06ead1d3bce22a84deb0) |
| 2. Attacker calls `transferFrom(vault, attacker, 0)`: a fake "you sent" entry | Sepolia | [0x53ccea4b…](https://sepolia.etherscan.io/tx/0x53ccea4bce5eaaaa8860b2acf9ea24a960acd36ae3e0ebac1c2b9822cff04627) |
| PoisonGuard detects the lookalike (`PoisonDetected`, ZeroValueSpoof) and requests a callback | Lasna | [0xa0551aab…](https://lasna.reactscan.net/tx/0xa0551aab72b6af8c523a295cc8d478be6bb70a25506e031281967f2dd4e5e86a) |
| 3. Callback flags the attacker in the vault (`Flagged`) | Sepolia | [0x620177e2…](https://sepolia.etherscan.io/tx/0x620177e2a6f6b9ef73866599cf246482f639c55f22c5d523937efcd2e237352c) |
| 4. Owner tries to pay the lookalike: reverts with `PoisonedAddress` | Sepolia | [0xf629b633…](https://sepolia.etherscan.io/tx/0xf629b633f39ddcff664e9c84d7d69164bd618bccb08de2044b5fc54571b79904) |

The attacker's tUSD balance stays 0.
