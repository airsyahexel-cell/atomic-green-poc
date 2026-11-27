# Atomic Green — Signature Replay + Flash-Loan Spot Manipulation

![tests](https://github.com/airsyahexel-cell/atomic-green-poc/actions/workflows/test.yml/badge.svg)
![Foundry](https://img.shields.io/badge/Foundry-1.10.1-yellow)
![Solidity](https://img.shields.io/badge/Solidity-0.8.24-363636)
![License](https://img.shields.io/badge/license-MIT-blue)

**One manager signature, twenty-one Uniswap V3 positions, and a flash loan: a ~$29,984 post-mortem and Foundry PoC.**

In August 2026, an attacker drained **29,984.270865 USDC** from Atomic Green on Arbitrum. The protocol's position manager authorised LP burns with a manager signature, but the signed digest did not bind the position ID, caller, nonce, deadline, or chain ID. A single legitimate signature was replayed across **21 different Uniswap V3 LP positions**. A **2,230,717.8 ARB** Aave flash loan was dumped into the ARB/USDC.e pool first, crashing the spot price. Each burn was settled at that manipulated price, with no TWAP, deviation bound, or slippage check. The attacker repaid the loan and routed the surplus through ARB → WETH → USDC.

This repository is an independent, defensive reconstruction. It contains:

- an **exact fork replay** of the historical attack transaction at block `492,104,034`, asserting the on-chain **29,984.270865 USDC** profit and **387,872.817037319676 ARB** pool loss;
- a deterministic local Foundry harness with mock ARB/USDC, LP positions, Aave flash loans, and an exit route;
- a vulnerable manager reconstruction, a price-guarded variant, and a fully fixed manager;
- six local regression tests plus one optional Arbitrum fork test;
- a detailed post-mortem and an audit checklist for signed LP actions.

> **Disclaimer:** This is security research and educational material. The harness is intended for local tests and forked state only. Do not use it against live contracts you do not own or have permission to test. The author is not responsible for misuse.

---

## TL;DR

| Item | Value |
|---|---|
| Chain | Arbitrum One (chain ID `42161`) |
| Date | 2026-08-07 16:18:12 UTC (reported as 8 August 2026 by some trackers) |
| Loss | **29,984.270865 USDC** |
| Positions burned | **21** Uniswap V3 LP positions |
| Flash loan | **2,230,717.8 ARB** from Aave V3 |
| Flash-loan premium | **1,115.3589 ARB** |
| Net ARB removed from pool | **387,872.817037319676 ARB** |
| Attack tx | [`0xbd4a009c…e3a9a`](https://arbiscan.io/tx/0xbd4a009cd609a05f1a64458969a1e2c2065472f0ee06a322246f155be12e3a9a) |
| Block | `492,104,035` |
| Attacker EOA | [`0xf8803DaE…6C7E`](https://arbiscan.io/address/0xf8803daE13a6757e53711214769b5fb52ec26c7e) |
| Attack contract | [`0x44d2D34E…7255`](https://arbiscan.io/address/0x44d2D34E148e1Da5c4291C110f6ff0E472037255) |
| Vulnerable business proxy | [`0x51fF48f2…42A8`](https://arbiscan.io/address/0x51ff48f2d43966be796692bdddfae96a435242a8) |
| Vulnerable business logic | [`0x62cc5522…4a0a`](https://arbiscan.io/address/0x62cc552215303341f9651e89db40e7336a394a0a) — selector `0xa806010f` (`partialBurn`) |
| Position manager proxy | [`0xF617a3Ad…69D9`](https://arbiscan.io/address/0xf617a3ad1f0ab9d9fe39e48d688bfe44562769d9) |
| AtomicLending | [`0xc1b67703…2504`](https://arbiscan.io/address/0xc1b677039892c048f2efb7e9c5da1b51fde92504) |
| ARB/USDC.e pool | [`0xcDa53B1F…DaD8`](https://arbiscan.io/address/0xcda53b1f66614552f834ceef361a8d12a0b8dad8) |
| Aave V3 pool | [`0x794a6135…14aD`](https://arbiscan.io/address/0x794a61358d6845594f94dc1db02a252b5b4814ad) |
| Manager signature | Same `(v,r,s)` replayed across 21 token IDs |
| Signed digest | `0x466fdbcf2220649c5bf370f3ea2212cbc14e6d657c9640a8d3456de8d213a402` |
| Recovered signer | [`0x075BFea8…a322`](https://arbiscan.io/address/0x075bfea814b2095bb4e964a89a0bd76ed7e7a322) |
| Root cause | Manager digest omits position ID, caller, nonce, deadline, and chain ID; burn priced from spot |
| Fix | EIP-712 binding + consumed nonce + deadline + amount check + TWAP/deviation guard |

### Quick start

```bash
forge test --no-match-contract ForkReplayTest

# Optional: exact historical replay. Requires an Arbitrum archive RPC.
export ARB_RPC_URL="https://..."
forge test --match-contract ForkReplayTest -vv
```

The local suite needs no RPC. The fork suite skips itself when `ARB_RPC_URL` is absent. Never commit the RPC URL.

---

## 1. Background: leveraged LP positions and a manager signature

Atomic Green is a non-custodial leveraged trading protocol on Arbitrum. Its first product routes leveraged exposure through Uniswap V3 concentrated-liquidity pools and borrows trading margin from its own lending pools. The LP positions the protocol manages are both collateral and settlement: the authority to burn a position is the authority to move the tokens inside it.

The position manager sits around the ARB/USDC.e pool at `0xcDa53B1F…DaD8`. It owns or manages Uniswap V3-style positions and can call the pool's `burn` and `collect` functions. The callable business surface is the proxy at `0x51fF48f2…42A8`, which delegates to the unverified implementation at `0x62cc5522…4a0a`. The `partialBurn` entry point has selector `0xa806010f`.

Before burning a position, the manager requires a signature from a privileged manager address. The contract recovers the signer with `ecrecover` and compares it with the stored manager. That is the entire authorization check.

The on-chain implementations are **unverified proxies**. The exact Solidity source is not public, so the local manager in this repository is an editorial reconstruction of the documented and traced behavior. The fork test does not depend on that reconstruction: it replays the historical `run(...)` call against real Arbitrum state.

---

## 2. Root cause

The incident is the composition of two independent defects. Either one fixed would have capped the loss.

### 2.1 The signed digest is a blank check

The manager signature covers a digest that omits every field that would make the authorization unique:

| Missing from the digest | Consequence |
|---|---|
| Position ID | One signature authorizes a burn on **any** LP position |
| Position manager | The same signature is honored across managers |
| Caller | Anyone can submit the signature |
| Nonce | Unlimited replay; no one-time-use invalidation |
| Deadline | No expiry window |
| Chain ID | Cross-chain replay of the same signature |
| Verifying contract | The signature is not bound to this deployment |
| Recipient | The proceeds can be redirected |

The public trace shows the same signature and the same recovered signer `0x075BFea8…a322` over the same hash `0x466fdbcf…a402` while the contract operates on different position IDs. The attacker did not forge a signature or break ECDSA. They copied one legitimate authorization and presented it 21 times.

A useful mental model: the manager signed a blank check. The contract verified that the signature was genuine, then cashed the check for whatever position the caller named.

### 2.2 The burn is priced from spot

Force-burning a position does not pay by itself. A Uniswap V3 burn returns the position's current token composition, which depends on the pool's price. Atomic Green valued the exit from the pool's **instantaneous** state, with no time-weighted average price (TWAP), no deviation bound, and no slippage check.

That made the burn composable with a flash loan:

1. Borrow a large amount of ARB.
2. Sell it into the ARB/USDC.e pool, crashing the spot.
3. Burn positions that are now almost entirely ARB.
4. Repay the loan with the burned ARB.
5. Sell the surplus through a separate route.

The spot is not an oracle. It is whatever the last swap in the current transaction left behind. Uniswap V3 lets anyone move it within a block, and a flash loan provides the capital to do so without risk.

### 2.3 The signed amount is not enforced

The manager also fails to bind the signed amount to the position's actual composition. The signature authorizes a burn of some amount, but the position manager burns the **full current composition**. After the price crash, a position that was 62.5% ARB becomes 100% ARB. The same authorization therefore returns more ARB than the manager signed for.

The local harness models this explicitly: the genuine signature covers `78,125 ARB`, while the manipulated burn returns `125,000 ARB` per position. The fixed manager rejects the mismatch with `AmountMismatch`.

### 2.4 The composition bug

Each component looks defensible in isolation:

- The manager checks that the signature recovers to the manager.
- The position manager returns the position's current composition.
- The pool computes the composition from its current price.

None of them establishes the end-to-end property that matters:

> This signature authorizes exactly this position, for this amount, to this recipient, once, at a price the caller cannot move in the same transaction.

That is the bug class: an authorization check that validates the evidence but not the subject.

---

## 3. The attack

```text
attacker                Aave V3               ARB/USDC.e pool           Atomic Green manager        Position manager
   │                       │                        │                          │                          │
   │ flashLoan(2.23M ARB)  │                        │                          │                          │
   ├──────────────────────▶│                        │                          │                          │
   │◀──────────────────────┤ 2,230,717.8 ARB        │                          │                          │
   │                       │                        │                          │                          │
   │ swap ARB -> USDC.e    │                        │                          │                          │
   ├───────────────────────┼───────────────────────▶│  spot crashes            │                          │
   │◀──────────────────────┼────────────────────────┤  18,485.478693 USDC.e    │                          │
   │                       │                        │                          │                          │
   │ partialBurn(id, sig)  │                        │                          │                          │
   ├───────────────────────┼────────────────────────┼─────────────────────────▶│ ecrecover == manager     │
   │                       │                        │                          ├─────────────────────────▶│
   │                       │                        │                          │  burn(id, attacker)      │
   │                       │                        │◀─────────────────────────┼──────────────────────────┤
   │◀──────────────────────┼────────────────────────┼──────────────────────────┤  ARB at crashed price    │
   │                       │                        │                          │                          │
   │        ... repeat the same signature for 21 position IDs ...              │                          │
   │                       │                        │                          │                          │
   │ repay 2,231,833.1589 ARB                         │                          │                          │
   ├──────────────────────▶│                        │                          │                          │
   │                       │                        │                          │                          │
   │ ARB -> WETH -> USDC   │                        │                          │                          │
   ├───────────────────────┼────────────────────────┼──────────────────────────┼─────────────────────────▶│
   │ 29,984.270865 USDC    │                        │                          │                          │
```

Step by step:

1. **Flash loan.** The attack contract borrows `2,230,717.8 ARB` from Aave V3. The premium is `1,115.3589 ARB`.
2. **Crash the spot.** It sells the borrowed ARB into the ARB/USDC.e pool, receiving `18,485.478693 USDC.e` and pushing the pool to an extreme price.
3. **Replay the signature.** It calls the manager's `partialBurn` selector across 21 position IDs. Each call carries the same manager signature. The manager recovers the same signer every time and authorizes the burn.
4. **Burn at the manipulated price.** The position manager burns each position and sends the current composition to the attacker. The pool's net ARB inventory falls by `387,872.817037319676 ARB`.
5. **Repay the loan.** The burned ARB repays `2,230,717.8 ARB` principal plus `1,115.3589 ARB` premium.
6. **Exit.** The surplus ARB is routed through ARB/WETH and WETH/USDC. The attacker receives `29,984.270865 USDC` and splits it into `10,000`, `10,000`, and `9,980` USDC transfers.

The two flaws are independent:

- The replay opened positions the attacker had no right to touch.
- The missing price guard made walking through that door profitable.

---

## 4. Reproduction

### 4.1 Exact fork replay

`test/ForkReplay.t.sol` forks Arbitrum at block `492,104,034`, the parent of the exploit block `492,104,035`. It calls the historical attack contract with the exact calldata from the attack transaction:

```solidity
run(
    2_230_717_800_000_000_000_000_000, // 2,230,717.8 ARB
    1,                                  // flag
    25_000_000_000                      // 25,000 USDC minimum
)
```

The test asserts both headline numbers:

- the attacker's USDC balance increases by exactly **29,984.270865 USDC**;
- the ARB/USDC.e pool loses **387,872.817037319676 ARB** (within 1e6 wei).

Run it with an Arbitrum archive RPC:

```bash
export ARB_RPC_URL="https://..."
forge test --match-contract ForkReplayTest -vv
```

Expected output:

```text
Ran 1 test for test/ForkReplay.t.sol:ForkReplayTest
[PASS] testForkReplay() (gas: 12476063)
Logs:
  attacker USDC before: 0
  attacker USDC after: 29984270865
  attacker USDC profit: 29984270865
  pool ARB before: 2180581680198812622810775
  pool ARB after: 1792708863161492946649656
  pool ARB loss: 387872817037319676161119

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

This is the strongest evidence in the repository: it uses the real attack contract, Aave pool, ARB/USDC.e pool, tokens, and state. It does not need the unverified Atomic Green source.

### 4.2 Deterministic local harness

The local suite isolates the two defects with original mocks:

| Contract | Role |
|---|---|
| `MockERC20` | ARB (18 decimals) and USDC (6 decimals) |
| `MockUniswapV3Pool` | Constant-product ARB/USDC pool with a manipulable spot and a slow TWAP |
| `MockPositionManager` | LP positions whose composition is priced from the pool's spot |
| `MockAavePool` | Flash loans with a 0.05% premium |
| `MockExitRouter` | Fixed-price ARB → USDC exit route |
| `AtomicGreenManager` | Vulnerable reconstruction: unbound digest, spot-priced burn |
| `AtomicGreenManagerPriceGuarded` | Same unbound digest, but rejects spot/TWAP deviation |
| `AtomicGreenManagerFixed` | EIP-712 binding, nonce, deadline, amount check, and price guard |
| `AtomicGreenAttack` | Flash loan → crash spot → replay 21 signatures → repay → exit |

The six local tests are:

1. **Genuine burn accepted** — a valid manager signature burns one position at the honest price.
2. **One signature, 21 positions** — the same signature is accepted for all 21 positions.
3. **Fixed manager rejects replay** — the same signature fails on a different position, and a second use fails because the nonce is spent.
4. **Flash-loan drain** — the vulnerable manager is drained, the loan is repaid, and the attacker profits.
5. **Price guard alone** — the flash-loan attack reverts with `PriceDeviation` even though the signature is still replayable.
6. **Fixed manager rejects manipulated genuine burn** — a valid signature is rejected at the manipulated price, and the amount check rejects it again if the TWAP catches up.

Run it:

```bash
forge test --no-match-contract ForkReplayTest -vv
```

Expected output:

```text
Ran 6 tests for test/AtomicGreen.t.sol:AtomicGreenTest
[PASS] testFixedManagerRejectsManipulatedGenuineBurn()
[PASS] testFixedManagerRejectsReplayAndNonceReuse()
[PASS] testFlashLoanManipulationDrainsVulnerableManager()
Logs:
  attacker USDC profit: 29978971633
  pool ARB removed: 394282200000000000000000
[PASS] testGenuineBurnIsAccepted()
[PASS] testOneManagerSignatureReplaysAcrossTwentyOnePositions()
Logs:
  ARB received by replay: 1404601390179404020312500
  USDC received by replay: 122039860973
[PASS] testPriceGuardAloneBlocksFlashLoanManipulation()

Suite result: ok. 6 passed; 0 failed; 0 skipped
```

The local profit is **29,978.971633 USDC**, close to the on-chain result but not identical. The local model is representative, not exact: the position sizes, pool reserves, and exit price are round numbers chosen to isolate the authorization and pricing failures. The fork test is the exact reproduction.

---

## 5. The fix

`src/AtomicGreenManagerFixed.sol` addresses both defects.

### 5.1 Bind the signature to one action

The manager uses EIP-712 with a domain separator that includes the chain ID and the verifying contract:

```solidity
DOMAIN_SEPARATOR = keccak256(abi.encode(
    keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
    keccak256("AtomicGreen"),
    keccak256("1"),
    block.chainid,
    address(this)
));
```

The signed struct binds every field that matters:

```solidity
bytes32 public constant BURN_TYPEHASH = keccak256(
    "Burn(uint256 positionId,address caller,address recipient,uint256 amount,uint256 nonce,uint256 deadline)"
);
```

`partialBurn` consumes a per-caller nonce, checks the deadline, and verifies the digest:

```solidity
require(block.timestamp <= deadline, "Expired");

uint256 nonce = nonces[msg.sender];
bytes32 digest = hashBurn(positionId, msg.sender, recipient, amount, nonce, deadline);
require(_recover(digest, signature) == managerSigner, "BadSignature");

nonces[msg.sender] = nonce + 1;
```

The nonce is incremented only after the signature passes, so an invalid signature cannot burn a legitimate caller's nonce.

The result: one signature authorizes one position, one caller, one recipient, one amount, one chain, and one use.

### 5.2 Never settle at a spot the caller can move

The fixed manager checks the pool's spot against its TWAP before burning:

```solidity
function _checkPrice() internal view {
    uint256 spot = pool.spotPrice();
    uint256 twap = pool.twapPrice();
    uint256 lower = (twap * (10_000 - maxDeviationBps)) / 10_000;
    uint256 upper = (twap * (10_000 + maxDeviationBps)) / 10_000;
    require(spot >= lower && spot <= upper, "PriceDeviation");
}
```

The TWAP only updates after a full period (`10 minutes` in the mock). A same-block flash loan cannot move the reference price. A 5% deviation bound is enough to reject the attack; production deployments should use a robust TWAP window and a conservative bound.

### 5.3 Bind the amount to the position

The signed amount must equal the position's current ARB composition:

```solidity
(uint256 arbOut, ) = positionManager.previewBurn(positionId);
require(arbOut == amount, "AmountMismatch");
```

This closes the second degree of freedom: even if an attacker obtains a valid signature, they cannot use it to burn a different amount after moving the price.

### 5.4 Defence in depth

The fix keeps both checks. Either one would have capped this incident:

| Scenario | Vulnerable | Price-guarded only | Fully fixed |
|---|---|---|---|
| Genuine burn at the honest price | pass | pass | pass |
| Same signature, different position | pass | pass | `BadSignature` |
| Same signature, second use | pass | pass | `BadSignature` (nonce) |
| Genuine signature, manipulated spot | pass | `PriceDeviation` | `PriceDeviation` |
| Genuine signature, manipulated amount | pass (burns more) | pass if price is honest | `AmountMismatch` |

The price-guarded variant is included to show that the economic amplifier can be removed independently of the signature binding. The fully fixed manager combines both.

---

## 6. Timeline

All times are UTC.

| Time | Event |
|---|---|
| 2026-08-07 15:23:06 | Attacker EOA `0xf880…6C7E` funded with `0.01867263 ETH`. |
| 2026-08-07 16:15:44 | Attack contract `0x44d2…7255` deployed. |
| 2026-08-07 16:18:12 | Attack transaction `0xbd4a…e3a9a` executes at block `492,104,035`. |
| 2026-08-07 16:21:00 | 10,000 USDC transferred to `0xbc66…6a7e`. |
| 2026-08-07 16:24:50 | 10,000 USDC transferred to `0x25ab…0b52`. |
| 2026-08-07 16:26:49 | 9,980 USDC transferred to `0x5e75…1a6e`. |
| 2026-08-08 | SlowMist and DefimonAlerts publish the incident; some trackers date it 8 August. |

The public analyses do not include an official Atomic Green post-mortem. The exploited contracts are unverified, and the audit history referenced by public write-ups covers earlier repositories, not the active implementations. This repository therefore separates what is verifiable on-chain from what is reconstructed.

---

## 7. Audit checklist for signed LP actions

Use this checklist on any contract that burns, withdraws, or rebalances an LP position after an off-chain authorization.

1. **Does the digest bind the position ID?** A signature for position A must not authorize position B.
2. **Does it bind the caller?** If anyone can submit the signature, the signer must have intended that.
3. **Does it bind the recipient?** Otherwise the proceeds can be redirected.
4. **Does it bind the amount and the action?** A signature for a partial burn must not authorize a full burn.
5. **Does it include a nonce that is consumed exactly once?** Test a second use of the same signature.
6. **Does it include a deadline?** Reject expired authorizations.
7. **Does it include the chain ID and verifying contract?** Use EIP-712, not a hand-rolled `keccak256(abi.encode(...))`.
8. **Is the nonce incremented only after the signature passes?** Otherwise an attacker can grief a legitimate caller.
9. **Is the exit priced from a manipulation-resistant source?** Prefer a TWAP or an external feed over a single pool's spot.
10. **Is there a deviation or slippage bound?** A same-block move should revert, not settle.
11. **Are there alternate entry points?** Audit `partialBurn`, `burn`, `withdraw`, `collect`, and any helper that accepts a caller-supplied order or position description.
12. **Test the four combinations:** genuine signature + genuine action, forged action + genuine signature, genuine action + manipulated price, and manipulated action + manipulated price. The second and third are the attack; the fourth is defence in depth.

The broader lesson is composition. The manager trusted the signature; the position manager trusted the pool; the pool reported whatever the last swap left behind. Each local check was plausible, but the end-to-end property — **one signature authorizes exactly one action at a price the caller cannot move** — was never established.

---

## 8. Repository layout

```text
atomic-green-poc/
├── src/
│   ├── AtomicGreenManager.sol              # vulnerable reconstruction
│   ├── AtomicGreenManagerPriceGuarded.sol  # price guard only
│   ├── AtomicGreenManagerFixed.sol         # EIP-712 + nonce + amount + price guard
│   ├── AtomicGreenAttack.sol               # flash loan + replay attack
│   ├── interfaces/
│   │   └── IAtomicGreenManager.sol
│   └── mocks/
│       ├── MockERC20.sol
│       ├── MockUniswapV3Pool.sol
│       ├── MockPositionManager.sol
│       ├── MockAavePool.sol
│       └── MockExitRouter.sol
├── test/
│   ├── AtomicGreen.t.sol                   # six local regression tests
│   └── ForkReplay.t.sol                    # exact Arbitrum replay
├── lib/forge-std/                          # vendored test library
├── .github/workflows/test.yml
├── .env.example
├── .gitignore
├── foundry.toml
├── LICENSE
├── NOTICE.md
└── README.md
```

---

## 9. Running from source

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (tested with `forge 1.10.1`)
- Git

### Local suite

```bash
forge test --no-match-contract ForkReplayTest
```

This needs no RPC and no external contracts. The local mocks are compiled from source.

### Exact fork replay

The fork test needs an Arbitrum One archive RPC because it reads state at block `492,104,034`.

```bash
export ARB_RPC_URL="https://..."
forge test --match-contract ForkReplayTest -vv
```

PowerShell:

```powershell
$env:ARB_RPC_URL = "https://..."
forge test --match-contract ForkReplayTest -vv
```

The URL is read from the environment and is never written to disk or printed by the test. Do not commit a real key.

### CI

The GitHub Actions workflow runs the local suite on every push and pull request. The fork job is available through `workflow_dispatch` and reads the `ARB_RPC_URL` repository secret. When the secret is absent, the fork test skips itself.

---

## 10. Scope and limitations

- **Defensive only.** The repository does not send mainnet transactions. The fork test uses `vm.createSelectFork` and executes locally against forked state.
- **The exploited contracts are unverified.** The local `AtomicGreenManager` is an editorial reconstruction based on the public trace and analyses, not a bytecode reproduction. The fork test is the exact historical replay and does not depend on the reconstruction.
- **The local mocks are minimal.** `MockUniswapV3Pool` is a constant-product pool, not a full Uniswap V3 implementation. `MockPositionManager` models range composition linearly. `MockAavePool` implements only the flash-loan premium. They are sufficient to demonstrate the authorization and pricing failures, not to model every edge case.
- **The local economic model is representative.** The local profit is `29,978.971633 USDC`; the exact on-chain profit is `29,984.270865 USDC`. The fork test is the authoritative number.
- **The fix is scoped to this contract.** Other deployments derived from the same manager, and any other handler that accepts a caller-supplied position description, need the same review.
- **No source is vendored from Atomic Green.** The real implementations are unverified; only short excerpts from public analyses are quoted. See [`NOTICE.md`](NOTICE.md).

---

## 11. References

1. SlowMist, *Atomic Green incident record*: <https://hacked.slowmist.io/?c=Arbitrum>
2. SlowMist alert: <https://x.com/SlowMist_Team/status/2086042810265055619>
3. DefimonAlerts (Decurity): <https://x.com/DefimonAlerts/status/2085979711163826236>
4. Olympix, *Atomic Green's $30K Loss*: <https://olympix.security/blog/atomic-greens-30k-loss-and-how-olympix-would-have-prevented-it>
5. Crypto Training, *Atomic (AtomicLending) — Signature Replay + Flash-Loan Spot Manipulation*: <https://crypto.training/hacks/2026-08-atomicatomiclendingoraclemanipulation>
6. anomly.rs, *Arbitrum LP Manager Signature Replay Exploit Analysis*: <https://anomly.rs/arbitrum-lp-manager-signature-replay-exploit>
7. Nominis, *August 2026 Crypto Exploits & Attacks*: <https://www.nominis.io/insights/nominis-monthly-report>
8. DefiLlama, *Atomic Green*: <https://defillama.com/protocol/atomic-green>
9. Attack transaction: <https://arbiscan.io/tx/0xbd4a009cd609a05f1a64458969a1e2c2065472f0ee06a322246f155be12e3a9a>
10. EIP-712: <https://eips.ethereum.org/EIPS/eip-712>
11. Uniswap V3 TWAP oracle documentation: <https://docs.uniswap.org/contracts/v3/guides/advanced/twap>
12. Aave V3 flash loans: <https://docs.aave.com/developers/guides/flash-loans>
13. Foundry Book: <https://book.getfoundry.sh/>

---

## License and attribution

The original harness, mocks, tests, and documentation in this repository are released under the **MIT License** (see [`LICENSE`](LICENSE)).

The Atomic Green contracts referenced in this analysis are **unverified** and are not vendored. `AtomicGreenManager.sol` is an original reconstruction of the documented behavior, not a copy of the on-chain source. `forge-std` is vendored under `lib/forge-std` and is licensed under MIT/Apache-2.0; see its license files.

Atomic Green, Aave, Uniswap, Arbitrum, and other names are trademarks of their respective owners. This repository is an independent security research project and is not affiliated with or endorsed by Atomic Green.
