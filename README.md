<p align="center">
  <img src="docs/assets/banner.png" alt="TIDESEAL — $TSEA on BNB Chain" width="100%">
</p>

# TIDESEAL Contracts ($TSEA)

> **Status: audit preparation (M1 build complete) — pre-audit, not deployed. No TSEA token exists on mainnet yet.**
> Nothing in this repository is an offer, a solicitation, or financial advice. Do not send funds to any address claiming to be TIDESEAL before the official deployment record is published here.

Smart contracts for **TIDESEAL ($TSEA)** on BNB Smart Chain (BEP-20): a fixed-supply token with a collect-only LP fee vault, an immutable fee router, a deterministic TWAP buyback-and-burn engine, and a time-locked founder alignment pool.

## Contracts

| File | Role |
|---|---|
| `src/TSEA.sol` | BEP-20 token, fixed 1,000,000,000 supply, own `burn(uint256)`, no owner/mint/tax/blacklist/pause/proxy |
| `src/FeeVault.sol` | Holds the PancakeSwap v3 LP NFT (`tokenId` immutable); `collect()` only forwards fees to `FeeRouter` |
| `src/FeeRouter.sol` | TSEA-side fees burned 100%; WBNB-side split 90% BurnEngine / 5% Ops / 3% Bounty / 2% Community |
| `src/BurnEngine.sol` | Tide Engine v1: 7-day epochs, WBNB reservoir, 60-min TWAP at the boundary, circuit breaker, `exactOutputSingle`, hard caps, burn |
| `src/FounderPool.sol` | 1% Redeem (10,000,000 TSEA; founder-only, fixed strike, monthly quota snapshot, 120-month window) + 2% Commitment (20,000,000 TSEA; monthly vesting); BP1 pro-rata burn |
| `src/FounderLock.sol` | Vesting ledger for Redeem (launch-anchored cliff 12 + linear 60 months, fully vested month 72) and Commitment (claimable from month 36) |
| `src/Bootstrap.sol` | One-shot deployer (CREATE, no admin): deploys core contracts, initializes the pool, mints the LP position to the predicted FeeVault address |
| `src/BurnEngineDeployer.sol` | One-shot helper tied to the Bootstrap controller; keeps Bootstrap runtime below the 24,576-byte EIP-170 limit |
| `src/libraries/TickMath.sol` | Port of Uniswap v3-core TickMath (GPL-2.0-or-later) |
| `src/interfaces/` | Local interfaces for TSEA/FeeRouter/FounderPool/FounderLock and PancakeSwap v3 |

## Key facts

- Supply: fixed 1,000,000,000 TSEA, allocated 97% single-sided LP (970M), 1% Redeem (10M), and 2% Commitment (20M). There is no presale or public sale (spec v1.4).
- Pool: PancakeSwap v3 TSEA/WBNB, fee tier 0.25% (2500), tick spacing 50.
- SwapRouter: `0x1b81D678ffb9C0263b24A97847620C99d213eB14` (8-field structs with `deadline`). **Not** the SmartRouter `0x13f4EA83D0bd40E75C8222255bc855a974568Dd4`, whose selectors differ.
- Initial FDV target: **$50,000** at BNB $458 (target price $0.00005 per TSEA), tick-rounded down (≤ 0.5%) for both token orientations. Example effective FDV: **$49,808.29**, with strike **`108,751,725,172`** wei per TSEA (about $0.0000498 per TSEA at BNB $458). LP range up to FDV $250,000,000 (effective example $249,635,084.13).
- Fee flow: TSEA side 100% burn; WBNB side 90% BurnEngine / 5% OpsVault / 3% BountyVault / 2% CommunityVault. Pancake v3's 68% LP share gives about 0.17% effective LP fee on the 0.25% tier.
- The core contracts have no admin, upgrade path, or proxy. Three separate 2-of-3 Safe multisigs receive the 10% non-burn WBNB share and are published before deployment.

## Documentation

| Document | What is inside |
|---|---|
| [`docs/TOKENOMICS.md`](docs/TOKENOMICS.md) | Allocation, pool and price, fee flow, Tide Engine rules, FounderPool/FounderLock, BP1 worked example |
| [`docs/SECURITY.md`](docs/SECURITY.md) | Permissions table, invariants, external assumptions, known limitations, validation status |
| [`docs/AUDIT-SCOPE.md`](docs/AUDIT-SCOPE.md) | In/out of scope, threat model, invariants, fork evidence, Gate 0 exit criteria |
| [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) | Frozen parameters, Bootstrap sequence, chunked oracle runbook, keeper operation, post-deploy verification |

## Build and test

Built with Foundry (v1.11.0), solc 0.8.30, OpenZeppelin Contracts 5.7.0, optimizer 200, `via_ir = true`, EVM `cancun`. The repository ships a devcontainer so builds and fork tests can run in GitHub Codespaces.

```bash
forge build
forge test
forge fmt --check

# BSC fork tests (real PancakeSwap v3 pool, NPM, SwapRouter)
# They are skipped automatically unless RUN_FORK_TESTS is set.
RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-rpc.publicnode.com \
  forge test --match-path "test/fork/*" -vv
```

Current results (31 December 2026, commit `4d93f37`; source files unchanged since `a981508`):

- 90 unit test functions passing: TSEA 9, FeeVault 14, FeeRouter 9, FounderPool 16, BurnEngine 18, Bootstrap 10, BurnEngineOrientation 2, DeploymentParams 3, Reentrancy 9. This includes 3 fuzz tests (512 runs each), 13 explicit reentrancy tests, 3 junk-NFT/recipient-squat tests, both-orientation tick/strike/FDV and BurnEngine tests, exact `effectiveIn`/`amountInMax`/`OutputMismatch`/`SpentTooMuch` and epoch-boundary tests, Bootstrap one-shot/atomicity tests, and the spec §7.3 BP1 example in Solidity.
- 4 stateful invariant suites (11 invariant functions) passing: FeeRouter conservation; FounderPool solvency, FounderLock accounting, and supply/vesting monotonicity; BurnEngine supply burn-only with no leftover TSEA in the engine, WBNB conservation between engine and router, and epoch-finality monotonicity; Bootstrap one-shot outcomes, deploy-state/atomicity consistency, post-deploy params/balances, and absence of admin selectors. Each invariant function executes 64 runs of 64 calls (4,096 calls total, 0 reverts).
- `forge test` without fork env: **94 passed, 0 failed, 5 skipped** (99 total). With `RUN_FORK_TESTS=1`: **5 BSC fork tests passed** on `4d93f37` (99 passed total): Bootstrap end-to-end (deploy gas 9,757,571); chunked oracle growth + `observe`; fee flow → settle → BP1 integration; below-minSpend retry; circuit-breaker skip.
- Off-chain math, keeper, and report generator in [`tideseal/tools`](https://github.com/tideseal/tools) (Rust): 10 core tests, 2 keeper tests, and 2 report tests.
- Slither 0.11.6 static analysis at commit `a981508` completed with 65 results across 14 detector classes and no Critical/High findings; raw log and triage live in the private HQ audit folder. Aderyn was not run because upstream retired it. The later commit `4d93f37` is test-only (`src/` unchanged) and Slither was not rerun on it. Independent human audit is still pending (Gate 0).

> Mainnet keys never go into Codespaces. Deployment happens only after independent audit (Gate 0), from a hardware wallet, with the audited commit recorded in `docs/DEPLOYMENT.md`.

## Repository layout

```text
src/                 contracts, interfaces, TickMath
test/                unit, invariant, and BSC fork tests (test/fork/*.fork.t.sol)
docs/                TOKENOMICS, SECURITY, AUDIT-SCOPE, DEPLOYMENT
.devcontainer/       Codespaces definition (Foundry 1.11.0 + Node 22)
.github/workflows/   CI (fmt, build, unit tests)
```

## Security

- Not audited yet. Do not call TSEA, these contracts, or this repository "audited" until an independent report over the deployed commit is published.
- No private keys, seeds, or `.env` files in this repository.
- Third-party agent skills are kept in a private maintenance repo, never here.
- See [`docs/SECURITY.md`](docs/SECURITY.md) for private disclosure guidance and known limitations.

## License

MIT for project files; see `LICENSE`. `src/libraries/TickMath.sol` is ported from Uniswap v3-core and is licensed **GPL-2.0-or-later** (see its SPDX header). The Rust constants in `tideseal/tools` that are derived from TickMath keep the same origin note.
