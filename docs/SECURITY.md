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
| `FounderPool` | `sync()` | Anyone | Moves matured Commitment tranches to `FounderLock` (months 37..96, `K / (97 - m)`). Idempotent. |
| `FounderPool` | `exerciseRedeem(amount)` | `founder` only | Sells Redeem tokens at the fixed strike in months 13..60, capped by cumulative eligibility `redeemEligibility(m)` with carry-forward (unused allowance is never lost inside the window). |
| `FounderPool` | `burnExpiredRedeem()` | Anyone | From month 61 (`month() > 60`), burns Redeem tokens that were never exercised. Never burns Commitment. |
| `FounderPool` | `onProtocolBurn(B, S)` | `burnEngine` only | Verifies supply and burns the pro-rata founder share. |
| `FounderLock` | `notifyRedeem` / `notifyCommitment` | `FounderPool` only | Updates vesting ledgers after tokens arrive; `notifyRedeem` records/merges a per-exercise tranche at the current month (max 48 tranches). |
| `FounderLock` | `claimRedeem()` / `claimCommitment()` | `founder` only | Transfers vested tokens to the founder. |
| `Bootstrap` | `deploy(cfg)` | Immutable `deployer` (the constructor caller), once | Deploys the full system and initializes the pool/LP. Others revert `NotDeployer()`; a second call reverts `AlreadyDone()`. No power after it completes. |
| `BurnEngineDeployer` | `deployBurnEngine(...)` | `controller` (the Bootstrap), once | Deploys `BurnEngine` at a predictable CREATE address. |

The only off-chain privileged roles are the three 2-of-3 Safe multisigs (OpsVault, BountyVault, CommunityVault) that receive fixed shares of WBNB fees. They have no control over `TSEA`, `FeeVault`, `FeeRouter`, `BurnEngine`, `FounderPool`, or `FounderLock`. Signer addresses must be published before deployment; one signer per Safe is the founder and two must be independent. Spec v1.4 off-chain policies: E2 founder/contributor pay from OpsVault (≤40%, invoice + co-signer, WBNB/stable not TSEA) and E4 Tide POL via OpsVault (up to 20% of monthly WBNB inflow: half swaps to TSEA, then that TSEA and the other half are paired into a wide-range TSEA/WBNB LP position held by the OpsVault Safe; starts once OpsVault holds ≥0.05 WBNB or at Gate 1; monthly disclosure; not a price floor).

## Core invariants

These are the properties the tests and the audit should keep checking.

1. Supply: `TSEA.totalSupply()` starts at 1,000,000,000 TSEA minus any wei dust burned by Bootstrap after the single-sided LP mint. It can only decrease, through `TSEA.burn`.
2. Fee split: for any WBNB amount routed, `toOps = floor(amount * 500 / 10000)`, `toBounty = floor(amount * 300 / 10000)`, `toCommunity = floor(amount * 200 / 10000)`, and `toEngine = amount - toOps - toBounty - toCommunity`.
3. FounderPool solvency: `TSEA.balanceOf(FounderPool) == redeemRemaining + commitmentUnvested` after every state-changing call, except for unsolicited donations.
4. FounderLock accounting: `TSEA.balanceOf(FounderLock) == redeemTotal + commitmentVested - redeemReleased - commitmentClaimed`; notifications come only from `FounderPool`; `redeemReleased <= redeemEntitlement() <= redeemTotal`; `0 <= redeemTrancheCount() <= 48`; `redeemTotal <= 5,000,000`, `commitmentVested <= 35,000,000`.
5. BP1: after `sync()`, with `P = redeemRemaining + commitmentUnvested`, `x = min(P, P * B / (S - P))` where `S` is supply before the engine burn; `xT = floor(x * T / P)`, `xK = x - xT` with the K cap; FounderLock balances are untouched.
6. Redeem eligibility: `exerciseRedeem` is open only for `13 <= m <= 60` (`WindowClosed` for `m > 60`; positive exercises for `m <= 12` revert `OverQuota` because eligibility is 0). Cumulative `redeemExercised` never exceeds `redeemEligibility(m)` = 0 for `m <= 12`, `floor(5,000,000e18 * (m - 12) / 48)` for `m = 13..59`, and `5,000,000e18` for `m >= 60`; cost equals `amount * strikePerTokenWei / 1e18`. `redeemRemaining + redeemExercised <= 5,000,000e18`.
6a. Redeem expiry: `burnExpiredRedeem()` reverts `NotExpired` while `m <= 60`; from `m >= 61` it burns exactly `redeemRemaining`, sets it to zero, emits `ExpiredRedeemBurned`, and leaves `commitmentUnvested`, `redeemExercised`, and FounderLock untouched.
6b. Commitment schedule: nothing vests for `m <= 36` (`lastVestMonth` starts at 36); for each synced month `j = 37..96` the tranche is `floor(K / (97 - j))` on the then-unvested K; after the month-96 sync `commitmentUnvested == 0`, `lastVestMonth == 96`, and later syncs are no-ops. `lastVestMonth` always stays in `[36, 96]`.
6c. Per-exercise Redeem vesting: each tranche `i` with `(amount_i, e_i)` is entitled to `floor(amount_i * V(m - e_i) / 48)` where `V(k) = 0` for `k <= 12`, `k - 12` for `13..59`, `48` for `k >= 60`; same-month exercises merge into one tranche; `redeemReleased` never exceeds `redeemEntitlement()`; `claimableCommitment()` is zero for `m <= 36` and equals `commitmentVested - commitmentClaimed` from `m >= 37`.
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
- **Redeem is founder-only and priced at launch (S5-flex).** If TSEA trades far above the strike, the founder has a valuable option. Under S5-flex the founder may exercise any amount up to the cumulative eligibility (`redeemEligibility(m)`, 1/48 of 5,000,000 per month added from month 13, full 5,000,000 from month 60) in months 13..60, with unused allowance carrying forward and no obligation to exercise each month. Exercised tokens then vest separately from each exercise month (cliff 12 + linear 48), so an exercise in month 60 is fully vested only at month 120 (the `MAX_MONTHS` cap). Unexercised Redeem is not auto-burned at month 60; anyone may burn it from month 61, so waiting past month 60 forfeits it. BP1 haircuts, the 48-month exercise window, the 12+48 per-tranche vest, the expiry burn, and the 120-month cap are the designed limits. This is a centralization and fairness consideration for reviewers and users.
- **Founder share is 4% initially.** 0.5% Redeem (5,000,000) + 3.5% Commitment (35,000,000) = 40,000,000 TSEA (LP 960,000,000 = 96%). Both are plain TSEA with no voting rights, no special class, and no contract privileges; the founder is only an immutable receiver/exerciser address.
- **Three Safes are off-chain trust.** FeeRouter cannot stop the Safes from receiving their 10% share, and the signers control those funds. The contracts do not protect against a compromised Safe signer set. E2 founder/contributor pay (≤40% OpsVault cap, invoice + co-signer, WBNB/stable not TSEA) is an off-chain OpsVault policy with no contract code.
- **Sync cost grows with idle time.** `FounderPool.sync()` loops over each elapsed Commitment month (37..96), at most 60 iterations. After a long idle period the first sync/claim is more expensive in gas; it remains permissionless and bounded. `FounderLock.redeemEntitlement()` loops over at most 48 tranches, and `notifyRedeem` scans at most 48 entries to merge same-month exercises.
- **Donations are not accounted for.** Sending TSEA or WBNB directly to a pool/engine either becomes spendable reservoir (BurnEngine) or surplus above `T + K` (FounderPool). It does not rewrite ledgers.
- ZK, post-quantum cryptography, and privacy pools are roadmap research topics, not deployed features. Encrypted receipts or ZK/PQC items remain research; do not claim them.
- **No CEX, listing, or price guarantees.** TSEA is a meme coin with no intrinsic value or expectation of financial return.

## Validation status (as of 31 December 2026)

| Check | Status |
|---|---|
| Foundry unit tests | 122 unit test functions passing at the S5-flex + 4% commit: TSEA 9, FeeVault 14, FeeRouter 9, FounderPool/FounderLock 44 (`FounderPoolTest` 40 + `FounderLockTrancheTest` 4), BurnEngine 18, Bootstrap 11, BurnEngineOrientation 3, DeploymentParams 3, Reentrancy 9, QuoteMath 2. Includes 3 fuzz tests (512 runs each), 13 explicit reentrancy tests, 3 junk-NFT/recipient-squat tests, both-orientation tests, BurnEngine quote/epoch-boundary tests, Bootstrap one-shot/atomicity tests, the S5-flex BP1 exact example, and the S5-flex founder schedule tests (cumulative eligibility/carry-forward, expiry, per-tranche vesting, Commitment cliff/tranches). `forge test` without fork env: **126 passed, 0 failed, 5 skipped** (131 total) |
| CI | GitHub Actions `CI` workflow | Run `52989188236` on commit `15caea0`: **success** (fmt check, `forge build --sizes`, `forge test`) |
| Invariant suites | 4 suites / 11 invariant functions passing at the S5-flex + 4% commit; each invariant function executes 64 runs of 64 calls (4,096 calls total, 0 reverts): `FeeRouterInvariantTest` (1 function: conservation, split floors, TSEA supply), `FounderPoolInvariantTest` (3 functions: pool solvency, FounderLock accounting with `redeemReleased <= redeemEntitlement`, tranche cap, zero Commitment before cliff, and supply/vesting monotonicity with `lastVestMonth` in [36, 96] and `redeemRemaining + redeemExercised <= 5M`), `BurnEngineInvariantTest` (3 functions), and `BootstrapInvariantTest` (4 functions, updated for 40M FounderPool / 960M LP). The FounderPool handler adds forward month jumps so expiry (`m >= 61`) and full Commitment vesting (`m >= 96`) are reached and exercised |
| BSC fork tests | **5 passing, 0 failed, 0 skipped at `15caea0`** (Codespace, 31 Dec 2026, `RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org forge test --match-path "test/fork/*" -vv`): Bootstrap end-to-end (deploy gas 10,030,194, 960M LP, 40M FounderPool, 5M Redeem + 35M Commitment, `lastVestMonth == 36`), chunked oracle growth + `observe` (chunks 1→501→502; first 500-slot chunk 11,155,617 gas, second 56,349 gas), and 3 integration tests updated for S5-flex (settlement at month 37 / epoch 159 with first Commitment tranche 583,333.333333333333333333, BP1, month-96 full vest + founder claim; below-minSpend retry; circuit-breaker skip). Note: `bsc-rpc.publicnode.com` returned Cloudflare HTTP 403 from the Codespace, so a BSC dataseed endpoint was used |
| Rust offline math, keeper, and report (`tideseal/tools`) | Separate repository, not modified by this contract change. Its founder-schedule helpers are not updated by this commit; the contract schedule here is authoritative for S5-flex (Redeem 5,000,000, months 13..60 cumulative, per-exercise cliff 12 + linear 48; Commitment 35,000,000, cliff 36 + 60 tranches 37..96) |
| Static analysis | **Slither 0.11.6 rerun at `15caea0`**: 105 results / 20 detector classes (5 High-impact / 32 Medium / 29 Low / 39 Informational), **no High-confidence High or Medium** findings. The 5 High-impact results are Medium-confidence false positives/known patterns (weak-prng on `_meanTick` floor modulo, incorrect-exp on OZ `Math.mulDiv`, 3 reentrancy-balance on lock-guarded `BurnEngine.settleEpoch`). FounderPool/FounderLock findings are benign: `incorrect-equality` in `notifyRedeem` (intentional month-key merge), `divide-before-multiply` in `onProtocolBurn` (unchanged BP1 floor order), `reentrancy-no-eth` on `onProtocolBurn`/`claimCommitment` (custom `_lock`), `uninitialized-local` on `entitled` (default 0), bounded `costly-loop` in `notifyRedeem` (≤48 entries), `timestamp` schedule comparisons. Earlier run at `a981508`: 65 results / 14 classes, triaged in HQ `audit/2026-12-31/AUDIT-PREP-2026-12-31.md`. Aderyn was not run (retired upstream) |
| Spec-to-code review | Internal read-only review PASS WITH NOTES (31 Dec 2026) on spec v1.4; S5-flex was founder-approved afterwards and implemented here. Re-review pending before audit freeze |
| Independent human review | Not started (Gate 0) |

The suite is 122 unit test functions, 4 invariant suites (11 invariant functions), and 5 BSC fork tests: `forge test` without fork env reports 126 passed / 5 skipped (131 total). Fork tests are skipped automatically unless `RUN_FORK_TESTS` is set; run them with `RUN_FORK_TESTS=1 BSC_RPC_URL=<archive-capable BSC RPC> forge test --match-path "test/fork/*"`. They fork BNB Chain mainnet and use real PancakeSwap v3 contracts, not mocks.

Test-coverage notes:

- S5-flex founder tests live in `test/FounderPool.t.sol` (`FounderPoolTest` 40 tests, `FounderLockTrancheTest` 4 tests). They cover: `redeemEligibility(m)` at every boundary and monotonicity over 0..70; `OverQuota` for m 0..12; cumulative carry-forward at m24/m25/m36/m37/m59/m60; full exercise at m60 in two calls (merged tranche); `WindowClosed` at m61; `NotExpired` at m60 and expiry burn at m61 (partial and no exercise) with Commitment untouched and fully vesting at m96; BP1 at m37/m60/m100/m61-after-expiry/no-op; Commitment month-by-month sync from 37..120 against an independent helper; claims at m37/m38/m96 with no double claim; per-tranche vesting boundaries for exercises at m13, m24 and m60 (zero through the cliff, first non-zero at k=13, full at k=60); same-month merge (including a 60-wei floor proof), multi-month sums, no over-release, total 5,000,000 max, and the 48-tranche cap.
- Reentrancy tests use test-only callback mocks (`test/mocks/CallbackERC20.sol`, `ReentrantCallee.sol`, plus callback hooks in `MockNPM`/`MockSwapRouter`) that catch and record the reverted reentrant call so the outer call can finish and state can be checked. `FounderLock.claimRedeem` has no external callback surface with the production callback-free TSEA; the token-callback test simulates a worst-case callback token. `BurnEngine` calls `pool.observe` via `STATICCALL`, so only the swap-router and `FounderPool.onProtocolBurn` callbacks can attempt state-changing reentry, and both are tested. FounderPool/FounderLock reentrancy tests were updated for the S5-flex months (exercise at m13/m37, first Commitment tranche at m37, Commitment claims from m37).
- Local Bootstrap tests use `MockBootstrapNPM`/`MockBootstrapPool` (real `TickMath` sqrt-price-to-tick relation); the fork suite still exercises the real PancakeSwap v3 NPM, pool, and SwapRouter.
- Source files under `src/` changed on the S5-flex commit: `FounderPool.sol`, `FounderLock.sol`, `Bootstrap.sol` (amounts only), `BurnEngine.sol` (local variable rename in `_quoteAtTick` to remove a compiler shadow warning; no logic change), and `interfaces/ITideseal.sol` (comments only). The BurnEngine/Bootstrap audit hardenings from `ce9973a` are kept.

## Build and license notes

- Compiler settings: Solidity 0.8.30, optimizer 200 runs, `via_ir = true`, EVM version `cancun` (`foundry.toml`).
- License: MIT for project files. `src/libraries/TickMath.sol` is ported from Uniswap v3-core and remains **GPL-2.0-or-later**; see its SPDX header and the README.
- No private keys, seeds, or `.env` files belong in this repository or in Codespaces.
