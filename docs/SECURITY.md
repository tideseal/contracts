# Security

> Status: **not audited, not deployed**. Gate 0 in the TIDESEAL Roadmap has not closed. Do not describe TSEA, these contracts, or this repository as audited until an independent report over the deployed commit is published and linked here.

## Reporting a vulnerability

- Do not open a public issue for an exploitable bug.
- Use GitHub's private vulnerability reporting (Security Advisories) on `tideseal/contracts`.
- Include the affected file and commit, a minimal reproduction, and the impact. Test-only helpers and gas griefing are still useful, but label them clearly.
- A paid bounty is not live yet: nothing is deployed and BountyVault holds no funds. The planned BB1 program pays from BountyVault after a fix is verified, with cash tiers for Critical, High, Medium, and Low findings plus an Honor Roll and SBT while the vault balance is below the reward; cash payouts start once BountyVault reaches $500.

## Trust model and permissions

The core contracts ship without an owner, upgrade path, or proxy. Every privileged-looking function is either permissionless or tied to an immutable role that cannot be changed after deployment.

| Contract | Function | Who can call it | What it can do |
|---|---|---|---|
| `TSEA` | `burn(amount)` | Any holder | Burns the caller's own TSEA. No mint, pause, blacklist, or owner. |
| `FeeVault` | `collect()` | Anyone | Calls `NPM.collect` for the fixed `tokenId` straight to `FeeRouter`, then calls `FeeRouter.route()`. |
| `FeeRouter` | `route()` | Anyone | Burns all TSEA it holds; splits all WBNB it holds 90/5/3/2. No arbitrary calls. |
| `BurnEngine` | `settleEpoch()` | Anyone | Buys TSEA with its own WBNB under TWAP, breaker, spend, output, and slippage limits; burns it; calls `FounderPool.onProtocolBurn`. |
| `FounderPool` | `sync()` | Anyone | Moves matured Commitment tranches to `FounderLock`. Idempotent. |
| `FounderPool` | `exerciseRedeem(amount)` | `founder` only | Sells Redeem tokens at the fixed strike, capped by the monthly quota snapshot. |
| `FounderPool` | `burnExpiredRedeem()` | Anyone | From month 120, burns Redeem tokens that were never exercised. |
| `FounderPool` | `onProtocolBurn(B, S)` | `burnEngine` only | Verifies supply and burns the pro-rata founder share. |
| `FounderLock` | `notifyRedeem` / `notifyCommitment` | `FounderPool` only | Updates vesting ledgers after tokens arrive. |
| `FounderLock` | `claimRedeem()` / `claimCommitment()` | `founder` only | Transfers vested tokens to the founder. |
| `Bootstrap` | `deploy(cfg)` | Immutable `deployer` (the constructor caller), once | Deploys the full system and initializes the pool/LP. Others revert `NotDeployer()`; a second call reverts `AlreadyDone()`. No power after it completes. |
| `BurnEngineDeployer` | `deployBurnEngine(...)` | `controller` (the Bootstrap), once | Deploys `BurnEngine` at a predictable CREATE address. |

The only off-chain privileged roles are the three 2-of-3 Safe multisigs (OpsVault, BountyVault, CommunityVault) that receive fixed shares of WBNB fees. They have no control over `TSEA`, `FeeVault`, `FeeRouter`, `BurnEngine`, `FounderPool`, or `FounderLock`. Signer addresses must be published before deployment; one signer per Safe is the founder and two must be independent. Spec v1.4 off-chain policies: E2 founder/contributor pay from OpsVault (≤40%, invoice + co-signer, WBNB/stable not TSEA) and E4 Tide POL via OpsVault (up to 20% of monthly WBNB inflow: half swaps to TSEA, then that TSEA and the other half are paired into a wide-range TSEA/WBNB LP position held by the OpsVault Safe; starts once OpsVault holds ≥0.05 WBNB or at Gate 1; monthly disclosure; not a price floor).

## Core invariants

These are the properties the tests and the audit should keep checking.

1. Supply: `TSEA.totalSupply()` starts at 1,000,000,000 TSEA minus any wei dust burned by Bootstrap after the single-sided LP mint. It can only decrease, through `TSEA.burn`.
2. Fee split: for any WBNB amount routed, `toOps = floor(amount * 500 / 10000)`, `toBounty = floor(amount * 300 / 10000)`, `toCommunity = floor(amount * 200 / 10000)`, and `toEngine = amount - toOps - toBounty - toCommunity`.
3. FounderPool solvency: `TSEA.balanceOf(FounderPool) == redeemRemaining + commitmentUnvested` after every state-changing call, except for unsolicited donations.
4. FounderLock accounting: `TSEA.balanceOf(FounderLock) == redeemTotal + commitmentVested - redeemReleased - commitmentClaimed`; notifications come only from `FounderPool`.
5. BP1: after `sync()`, with `P = redeemRemaining + commitmentUnvested`, `x = min(P, P * B / (S - P))` where `S` is supply before the engine burn; `xT = floor(x * T / P)`, `xK = x - xT` with the K cap; FounderLock balances are untouched.
6. Redeem quota: cumulative `exerciseRedeem` in one month never exceeds the snapshot `monthCap = T / (120 - m)` taken at the first exercise of that month; cost equals `amount * strikePerTokenWei / 1e18`; the window closes at month 120.
7. Tide Engine limits: spend never exceeds `min(reservoir * 25%, 2 WBNB)`; output never exceeds `5,000,000 TSEA`; the WBNB actually spent never exceeds `amountInMax` and `amountInMax <= spend`; received TSEA equals `desiredOut`; state does not move on revert.
8. Settlement finality: `lastFinalizedEpoch` only increases; TWAP baseline `lastTseaTick` and `lastTwapSet` update only on a buy or a breaker skip, never on an expired epoch or a below-minSpend no-op.
9. Bootstrap atomicity: if any step of `Bootstrap.deploy` fails, nothing is left deployed; the Bootstrap and `BurnEngineDeployer` cannot be reused.
10. Code size: every deployed runtime is under the EIP-170 limit of 24,576 bytes (`Bootstrap` uses `BurnEngineDeployer` to stay under it).

## External dependencies and assumptions

- **OpenZeppelin Contracts 5.7.0** (`ERC20`, `SafeERC20`, `Math`, `ReentrancyGuard` not used; hand-rolled locks). Bugs in the pinned library are assumed out of scope, but reviewers should check how it is used.
- **PancakeSwap v3** Factory, NonfungiblePositionManager, Pool (fee 2500), and SwapRouter at `0x1b81D678ffb9C0263b24A97847620C99d213eB14`. The pool's TWAP is the only price source. If PancakeSwap changes protocol fee parameters, the LP share of fees changes.
- **WBNB** at `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c` is treated as a standard WETH9-style token.
- **SwapRouter choice matters.** `0x13f4EA83D0bd40E75C8222255bc855a974568Dd4` is the SmartRouter and does **not** match the 8-field `exactOutputSingle` struct used by `BurnEngine`. Only the SwapRouter at `0x1b81...` has the `deadline`-bearing selector `0xdb3e2198`. Deploying with the wrong address would make `settleEpoch()` revert at the swap.
- **Oracle cardinality.** A fresh pool starts with cardinality 1. Growing to 16,000 is done after deployment in chunks. Until the oracle has enough history, `settleEpoch()` fails closed (`observe` reverts `OLD`) and the epoch can be retried inside the 30-minute window.

## Known limitations and trade-offs

- **Single-venue 60-minute TWAP.** A trader or flash-loan user who can hold the pool price for the 60 minutes before an epoch boundary can influence `meanTick`. The engine limits damage with the 487-tick circuit breaker, the 25% / 2 WBNB spend cap, the 1.5% slippage headroom, the hard 5,000,000 TSEA output cap, and the 0.05 WBNB minimum. The TWAP window and breaker are mitigations, not a guarantee against a well-funded manipulator.
- **Missed windows are permanent.** Settlement is only valid for 30 minutes after a boundary. A missed window is finalized as expired with no buyback; the reservoir carries forward.
- **Below-minSpend is a retry, not a rollover.** If `spend < 0.05 WBNB`, `settleEpoch()` returns without changing anything. It can be called again until the window closes. Gas is spent on the no-op call only if a keeper sends it.
- **BP1 keeps, but does not fix, the founder share.** At each engine buyback BP1 preserves the pool ratio `P / S`; it does not push the share down between events. Commitment vesting and Redeem exercises move tokens out of `FounderPool` into `FounderLock` (`P` falls while `S` is unchanged), so the pool ratio falls. TSEA fee burns and voluntary holder burns shrink `S` without changing `P`, so the pool ratio rises. An engine buyback burns from both `S` and `P` in the same settlement and leaves `P / S` unchanged; tokens already in `FounderLock` are never haircuted. See `TOKENOMICS.md`.
- **Redeem is founder-only and priced at launch.** If TSEA trades far above the strike, the founder has a valuable option; the monthly quota snapshot, launch-anchored vesting, and BP1 are the designed limits. This is a centralization and fairness consideration for reviewers and users.
- **Three Safes are off-chain trust.** FeeRouter cannot stop the Safes from receiving their 10% share, and the signers control those funds. The contracts do not protect against a compromised Safe signer set.
- **Sync cost grows with idle time.** `FounderPool.sync()` loops over each elapsed month, up to 120 iterations. After a long idle period the first sync/claim is more expensive in gas; it remains permissionless and bounded.
- **Donations are not accounted for.** Sending TSEA or WBNB directly to a pool/engine either becomes spendable reservoir (BurnEngine) or surplus above `T + K` (FounderPool). It does not rewrite ledgers.
- ZK, post-quantum cryptography, and privacy pools are roadmap research topics, not deployed features. Encrypted receipts or ZK/PQC items remain research; do not claim them.
- **No CEX, listing, or price guarantees.** TSEA is a meme coin with no intrinsic value or expectation of financial return.

## Validation status (as of 31 December 2026)

| Check | Status |
|---|---|
| Foundry unit tests | 90 unit test functions passing (commit `4d93f37`): TSEA 9, FeeVault 14, FeeRouter 9, FounderPool 16, BurnEngine 18, Bootstrap 10, BurnEngineOrientation 2, DeploymentParams 3, Reentrancy 9. Includes 3 fuzz tests (TSEA burn supply cap, FeeVault collect routing, FeeRouter split; 512 runs each), 13 explicit reentrancy tests, 3 junk-NFT/recipient-squat tests, both-orientation tick/strike/FDV and BurnEngine tests, BurnEngine boundary/expiry/multi-epoch/`OutputMismatch`/`SpentTooMuch`/`amountInMax` tests, Bootstrap one-shot/atomicity tests, and the spec §7.3 BP1 example in Solidity. `forge test` without fork env: 94 passed, 0 failed, 5 skipped (99 total) |
| Invariant suites | 4 suites / 11 invariant functions passing (commit `4d93f37`); each invariant function executes 64 runs of 64 calls (4,096 calls total, 0 reverts): `FeeRouterInvariantTest` (1 function: conservation, split floors, TSEA supply), `FounderPoolInvariantTest` (3 functions: pool solvency, FounderLock accounting, supply/vesting monotonicity), `BurnEngineInvariantTest` (3 functions: supply burn-only with no leftover TSEA in the engine, WBNB conservation engine-to-router, epoch-finality monotonic), and `BootstrapInvariantTest` (4 functions: one-shot outcomes, deploy-state/atomicity consistency, post-deploy params/balances, no admin selectors). The Bootstrap handler drives four valid config variants, non-deployer attempts, 12 invalid-config kinds, four late-failure modes (wrong tick, rogue engine helper, mint revert, zero liquidity), replay attempts, helper redeploy attempts, and zero-fee `FeeVault.collect()` pokes |
| BSC fork tests | 5 passing on `4d93f37` (re-run 31 Dec 2026 in Codespace): Bootstrap end-to-end (deploy gas 9,757,571), chunked oracle growth + `observe`, integration fee flow + settle + BP1, below-minSpend retry, circuit-breaker skip |
| Rust offline math, keeper, and report (`tideseal/tools`) | 10 core tests, 2 keeper tests, and 2 report tests passing; clippy `-D warnings`, fmt clean (CI run 52892649341 at tools commit `302d25b`); `tide_engine_quote` mirrors the v1.3 `effectiveIn` headroom; founder-schedule helpers match spec v1.4 / `FounderLock` (Redeem cliff 12 + linear 60 months, fully vested at month 72; Commitment claimable from month 36; initial Redeem 10,000,000) |
| Static analysis | Slither 0.11.6 run on 31 Dec 2026 at commit `a981508`: 65 results / 14 detector classes, **no Critical or High**; triage in HQ `audit/2026-12-31/AUDIT-PREP-2026-12-31.md` and raw log. Aderyn was not run because upstream retired it (release `aderyn-v0.6.8`, binaries withdrawn 13 Nov 2026). Commit `4d93f37` is test/docs-only (`src/` unchanged since `a981508`); Slither was not rerun on it |
| Spec-to-code review | Internal read-only review PASS WITH NOTES (31 Dec 2026); Medium/Low findings fixed or tracked before audit freeze |
| Independent human review | Not started (Gate 0) |

The suite is 90 unit test functions, 4 invariant suites (11 invariant functions), and 5 BSC fork tests: `forge test` without fork env reports 94 passed / 5 skipped, and with `RUN_FORK_TESTS=1` all 5 fork tests pass (99 passed total). Fork tests are skipped automatically unless `RUN_FORK_TESTS` is set; run them with `RUN_FORK_TESTS=1 BSC_RPC_URL=<archive-capable BSC RPC> forge test --match-path "test/fork/*"`. They fork BNB Chain mainnet and use real PancakeSwap v3 contracts, not mocks.

Test-coverage notes for the D-08 additions:

- Reentrancy tests use test-only callback mocks (`test/mocks/CallbackERC20.sol`, `ReentrantCallee.sol`, plus callback hooks in `MockNPM`/`MockSwapRouter`) that catch and record the reverted reentrant call so the outer call can finish and state can be checked. `FounderLock.claimRedeem` has no external callback surface with the production callback-free TSEA; the token-callback test simulates a worst-case callback token. `BurnEngine` calls `pool.observe` via `STATICCALL`, so only the swap-router and `FounderPool.onProtocolBurn` callbacks can attempt state-changing reentry, and both are tested.
- Local Bootstrap tests use `MockBootstrapNPM`/`MockBootstrapPool` (real `TickMath` sqrt-price-to-tick relation); the fork suite still exercises the real PancakeSwap v3 NPM, pool, and SwapRouter.
- Source files under `src/` were not modified by `4d93f37`; deployed bytecode is unchanged from `a981508`.

## Build and license notes

- Compiler settings: Solidity 0.8.30, optimizer 200 runs, `via_ir = true`, EVM version `cancun` (`foundry.toml`).
- License: MIT for project files. `src/libraries/TickMath.sol` is ported from Uniswap v3-core and remains **GPL-2.0-or-later**; see its SPDX header and the README.
- No private keys, seeds, or `.env` files belong in this repository or in Codespaces.
