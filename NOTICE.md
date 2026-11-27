# Notices and attribution

## Atomic Green

The Atomic Green contracts involved in the August 2026 incident are
**unverified proxies** on Arbitrum. Their Solidity source is not publicly
available, so no Atomic Green source is vendored in this repository.

- Vulnerable business proxy: `0x51ff48f2d43966be796692bdddfae96a435242a8`
- Business logic implementation: `0x62cc552215303341f9651e89db40e7336a394a0a`
- Position manager proxy: `0xf617a3ad1f0ab9d9fe39e48d688bfe44562769d9`

`src/AtomicGreenManager.sol` is an **original, editorial reconstruction** of
the behavior described in public traces and analyses. It is not a copy of the
on-chain bytecode and should not be treated as the deployed source. The fork
test in `test/ForkReplay.t.sol` replays the historical attack transaction
against real Arbitrum state and does not depend on this reconstruction.

## Foundry standard library

`lib/forge-std` is the Foundry standard library, vendored so the repository
builds without submodule initialization.

- License: MIT or Apache-2.0 (see `lib/forge-std/LICENSE-MIT` and
  `lib/forge-std/LICENSE-APACHE`)
- Source: <https://github.com/foundry-rs/forge-std>

## Public analyses

The post-mortem references public incident analyses and alerts. They are
credited in `README.md` and are not redistributed here.

- SlowMist: <https://hacked.slowmist.io/?c=Arbitrum>
- DefimonAlerts (Decurity): <https://x.com/DefimonAlerts/status/2085979711163826236>
- Olympix: <https://olympix.security/blog/atomic-greens-30k-loss-and-how-olympix-would-have-prevented-it>
- Crypto Training: <https://crypto.training/hacks/2026-08-atomicatomiclendingoraclemanipulation>
- anomly.rs: <https://anomly.rs/arbitrum-lp-manager-signature-replay-exploit>
- Nominis: <https://www.nominis.io/insights/nominis-monthly-report>

## Trademarks

Atomic Green, Aave, Uniswap, Arbitrum, and other names are trademarks of
their respective owners. This repository is an independent security research
project and is not affiliated with or endorsed by Atomic Green.
