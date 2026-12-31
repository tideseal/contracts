# Audit Scope

> This scope is for planning and Gate 0. The audited commit will be a specific commit hash recorded here before the review starts; the deployment commit must equal that audited commit. Earlier commits and moving branches are not an audit target.

## In scope

Solidity sources under `src/`:

| File | Approx. role |
|---|---|
| `src/TSEA.sol` | Fixed-supply BEP-20, own `burn` |
| `src/FeeVault.sol` | Custodian of the PancakeSwap v3 LP NFT; collect-only |
| `src/FeeRouter.sol` | Immutable fee splitter; TSEA burn, WBNB 90/5/3/2 |
| `src/BurnEngine.sol` | Tide Engine v1: TWAP buyback and burn, circuit breaker, caps |
| `src/FounderPool.sol` | 4% founder pool: Redeem 5,000,000 (paid, months 13..60 cumulative eligibility/carry-forward, expiry burn from month 61) and Commitment 35,000,000 (36-month cliff, 60 monthly tranches at months 37..96); BP1 |
| `src/FounderLock.sol` | Per-exercise Redeem tranches (cliff 12 + linear 48 from the exercise month, max 48 entries) and Commitment claims from month 37 |
| `src/Bootstrap.sol` | One-shot deterministic deployment and pool/LP bootstrap |
| `src/BurnEngineDeployer.sol` | One-shot helper deployed by Bootstrap to keep code sizes under 24 KB |
| `src/libraries/TickMath.sol` | Port of Uniswap v3-core TickMath (GPL-2.0-or-later) |
| `src/interfaces/ITideseal.sol` | Local interfaces for TSEA, FeeRouter, FounderPool, FounderLock |
| `src/interfaces/IPancakeV3.sol` | Local interfaces for NPM, Factory, Pool, SwapRouter, WETH9 |

Build configuration: `foundry.toml` (Solidity 0.8.30, optimizer 200, `via_ir = true`, EVM version `cancun`), `remappings.txt`, pinned dependencies `lib/openzeppelin-contracts` v5.7.0 and `lib/forge-std` v1.18.0.

## Out of scope

- `test/` mocks and test-only contracts, except as a check on what the tests actually exercise.
- `tideseal/tools` Rust workspace, keeper, CLI, report generator, and any off-chain operators.
- Frontend, Cloudflare Pages site, dashboards, Telegram/Discord bots, and social accounts.
- PancakeSwap v3 and OpenZeppelin internals. Their behavior is an external assumption and should be checked at the integration boundary, not re-audited from scratch.
- Economic games outside the contracts, exchange listings, market making, and legal/securities classification.

## External contracts pinned for the deployment

| Contract | Address (BNB Smart Chain) | Notes |
|---|---|---|
| WBNB | `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c` | Standard WETH9-style |
| PancakeSwap v3 Factory | `0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865` | `getPool` for fee 2500 |
| NonfungiblePositionManager | `0x46A15B0b27311cedF172AB29E4f4766fbE7F4364` | LP NFT, `createAndInitializePoolIfNecessary`, `mint`, `collect` |
| PancakeSwap v3 SwapRouter | `0x1b81D678ffb9C0263b24A97847620C99d213eB14` | 8-field `exactInputSingle`/`exactOutputSingle` with `deadline` |
| SmartRouter (do not use) | `0x13f4EA83D0bd40E75C8222255bc855a974568Dd4` | 7-field structs without `deadline`; incompatible selectors |

Pool parameters: TSEA/WBNB, fee `2500` (0.25%), tick spacing `50`. At the time of writing PancakeSwap v3 retains 32% of swap fees as protocol fee, giving LPs a 68% share (about 0.17% effective on the 0.25% tier). The fork integration test measures this on a real pool swap.

## Required invariants and properties

Reviewers should confirm the tests and code enforce at least these; add more where useful.

### Supply and token
- `totalSupply` never increases after Bootstrap; the only burn path is `TSEA.burn`, callable by any holder for its own balance.
- `TSEA` exposes no owner, mint, pause, blacklist, fee/tax, or upgrade selectors.

### Fee flow
- `FeeVault.collect()` can only call `NPM.collect` for its immutable `tokenId` and route to the immutable `FeeRouter`; the LP NFT cannot leave `FeeVault`.
- `FeeRouter.route()` burns all TSEA held; WBNB split rounds in favor of `BurnEngine`; `toEngine + toOps + toBounty + toCommunity` equals the full WBNB balance.
- Reentrancy through a malicious token or vault cannot drain `FeeVault` or `FeeRouter`.
- `route()` reverts if `burnEngine` has no code (prevents burning WBNB into an EOA).

### Tide Engine / BurnEngine
- Epoch indexing: first settleable boundary is `startTime + epochDuration`; only the latest boundary can settle; `lastFinalizedEpoch` is monotonic.
- Expired epoch (`delta > maxSettleDelay`) finalizes with no spend and leaves the TWAP baseline and `lastTwapSet` unchanged.
- Circuit breaker: triggers only when `lastTwapSet` is true and normalized `tseaTick - lastTseaTick > maxTwapRiseTicks`; skip is terminal and updates `lastTseaTick`; buy resets the baseline to the new `tseaTick`.
- Spend is `min(reservoir * spendBps / 10000, maxSpendPerEpoch)`; if below `minSpend`, state is unchanged and retry in the same window works.
- Output cap: `desiredOut <= maxBuyPerEpoch` even when the TWAP quote is larger.
- Slippage headroom: `effectiveIn = spendAfterFee * (10000 - maxSlippageBps) / 10000`; `amountInMax = min(twapIn(desiredOut) + ceil(1.5%), spend)`; actual WBNB pulled by the router never exceeds `amountInMax` and spend; a price move beyond the 1.5% budget must revert, not overspend.
- Received TSEA must equal `desiredOut` (`OutputMismatch`); WBNB spent must not exceed `amountInMax` or `spend` (`SpentTooMuch`).
- On any revert (oracle `OLD`, router revert, FounderPool revert), no state changes leak; a later retry in the window succeeds if conditions are fixed.
- `settleEpoch()` cannot reenter through a malicious pool/router/FounderPool; approvals are reset to zero after the swap.

### FounderPool and FounderLock (S5-flex, 4% founder pool)
- `T + K` invariant; `FounderPool` never spends tokens belonging to `FounderLock`. Supply: 960,000,000 LP + 5,000,000 Redeem + 35,000,000 Commitment = 1,000,000,000; `Bootstrap.LP_AMOUNT = 960,000,000e18`, `Bootstrap.FOUNDER_POOL_AMOUNT = 40,000,000e18`, `FounderPool.INITIAL_REDEEM = 5,000,000e18`, `FounderPool.INITIAL_COMMITMENT = 35,000,000e18`.
- **Redeem exercise window:** founder-only `exerciseRedeem(amount)` at `msg.value = amount * strikePerTokenWei / 1e18`; open in full months 13..60 inclusive. `m > 60` reverts `WindowClosed`; any positive exercise with `m <= 12` reverts `OverQuota` because cumulative eligibility is 0. `amount == 0` reverts `ZeroAmount`; wrong value reverts `BadValue`.
- **Redeem cumulative eligibility:** `redeemEligibility(m)` = 0 for `m <= 12`, `floor(5,000,000e18 * (m - 12) / 48)` for months 13..59, `5,000,000e18` for `m >= 60`. The invariant is `redeemExercised + amount <= redeemEligibility(m)` and `amount <= redeemRemaining` (else `OverQuota`), so unused allowance carries forward and there is no mandatory monthly batch. `redeemRemaining + redeemExercised <= 5,000,000e18`; `redeemRemaining == 5,000,000e18 - redeemExercised - BP1 Redeem burns - expired burns`.
- **Redeem expiry:** `burnExpiredRedeem()` is permissionless, calls `_sync()` first, reverts `NotExpired` while `month() <= 60`, and from month 61 burns exactly `redeemRemaining`, sets it to zero, and emits `ExpiredRedeemBurned`. It must not burn Commitment or touch FounderLock; it is not automatic at month 60.
- **Commitment schedule:** `lastVestMonth` starts at 36; `sync()` is idempotent and permissionless and for each `j = lastVestMonth + 1 .. min(m, 96)` moves `floor(K / (97 - j))` (K = unvested before that month) to `FounderLock`. Nothing vests through month 36; month 37 is the first tranche (`35,000,000 / 60 = 583,333.333333333333333333`); K reaches exactly 0 at month 96; `lastVestMonth` never exceeds 96 and later syncs are no-ops.
- **BP1:** `x <= P`, split `xT = floor(x * T / P)`, `xK = x - xT` with the K cap; `TSEA.totalSupply()` check before and after the engine burn; pool balance never below `T + K`; sync runs first; after month 96 K is 0 so only T is haircuted; after expiry T is 0 so only K is haircuted; `P == 0` or `engineBurned == 0` is a no-op.
- **FounderLock Redeem tranches:** every `notifyRedeem(amount)` records/merges a `(amount, e)` tranche at the lock's current `month()`; same-month exercises merge; at most `MAX_REDEEM_TRANCHES = 48` distinct months (a 49th distinct month reverts `TooManyTranches`). For each tranche, `k = clamp(m - e, 0, 120)` and `V(k) = 0` for `k <= 12`, `k - 12` for 13..59, 48 for `k >= 60`; `redeemEntitlement = sum floor(amount_i * V(k_i) / 48)`; `claimableRedeem = redeemEntitlement - redeemReleased`; `redeemReleased` never exceeds entitlement. Exercise at m13: zero through m25, first non-zero m26 (1/48), full m73. Exercise at m60: zero through m72, first non-zero m73, full m120 (the `MAX_MONTHS` cap).
- **FounderLock Commitment:** `claimableCommitment()` is zero while `month() <= 36` and equals `commitmentVested - commitmentClaimed` from month 37; only founder can claim; only FounderPool can notify; reentrancy safe.
- `FounderLock.claimCommitment()` syncs FounderPool first so a stale `K` does not block matured claims.
- Founder tokens are ordinary TSEA: no voting rights, no special class, no governance selectors; E2 (OpsVault ≤40% cap, invoice + co-signer, WBNB/stable not TSEA) is an off-chain policy with no contract code.

### Bootstrap and deployment
- `Bootstrap.deploy(cfg)` can run once; all predicted CREATE addresses match; `BurnEngineDeployer` is tied to its controller and can deploy only once.
- Pool is initialized with the exact `sqrtPriceX96` and expected tick; LP NFT is minted to the predicted `FeeVault`; `FeeVault` constructor checks owner, pair, and fee tier; remaining Bootstrap balance after seeding FounderPool is dust and is burned.
- No observation cardinality call is made inside Bootstrap; deploying with a wrong router address must be rejected in the deployment checklist, not silently accepted by the constructor (the constructor only checks that the router has code).
- No admin or rescue function remains on any deployed contract.
- Runtime bytecode sizes stay under EIP-170 (24,576 bytes) with `via_ir = true`, optimizer 200.

## Threat model (questions to answer)

1. Can an attacker mint TSEA, steal LP fees, or move the LP NFT out of `FeeVault`?
2. Can an attacker make `BurnEngine` overspend, spend more than 25% / 2 WBNB, buy more than 5,000,000 TSEA, or make it skip/burn FounderLock tokens?
3. Can a manipulator profit by pushing the 60-minute TWAP across the boundary? What is the cheapest manipulation that survives the 487-tick breaker, 1.5% slippage headroom, and 0.05 WBNB minimum? Who loses?
4. Can a griefer cause a denial of service in `collect`, `route`, `settleEpoch`, `sync`, `claim`, or `exerciseRedeem` at acceptable cost? Which paths are permissionless and fail-closed?
5. Can a malicious founder or leaked founder key extract more than the cumulative Redeem eligibility (`redeemEligibility(m)`), exercise after month 60, claim Redeem before an exercise tranche's cliff, claim more than its per-tranche entitlement, or claim Commitment before month 37? Can anyone grief expiry or skip Commitment vesting?
6. Can `Bootstrap` be front-run, replayed, or left in a partially deployed state?
7. What happens if the pool has no liquidity, the oracle has fewer observations than the window needs, or the swap route runs out of TSEA?
8. Are there selector clashes or unsafe external calls in `Bootstrap` (NPM `mint`, low-level approvals, predicted address calls)?
9. Does a wrong external address (for example the SmartRouter instead of the SwapRouter) fail loudly, and where is it caught in deployment?
10. Can direct token donations, dust, or rounding be turned into profit or break accounting?

## Known changes to scrutinize

- **S5-flex + 4% founder pool (founder-approved 31 Dec 2026, this commit):** allocation is 96% LP (960M) / 0.5% Redeem (5M) / 3.5% Commitment (35M); founder pool = 4% (40M), plain TSEA with no voting rights or special class. `FounderPool.exerciseRedeem` replaced the old `monthCap`/`monthCapMonth`/`exercisedInMonth` snapshot with cumulative carry-forward eligibility `redeemEligibility(m)` (0 for m<=12, `floor(5,000,000e18*(m-12)/48)` for 13..59, full from m60) over months 13..60 and tracks `redeemExercised`; `redeemRemaining` is the unexercised balance. `burnExpiredRedeem` now opens at month 61 (`NotExpired` through month 60) and burns only Redeem. Commitment vesting changed from 120 linear months to a 36-month cliff plus 60 monthly tranches at months 37..96 (`K / (97 - j)`; `commitmentUnvested == 0` at month 96). `FounderLock` replaced launch-anchored Redeem vesting with per-exercise tranches (`RedeemTranche{amount, month}`, public `redeemTranches` + `redeemTrancheCount`, `MAX_REDEEM_TRANCHES = 48`, `VEST_MONTHS = 48`, `COMMITMENT_CLIFF_MONTHS = 36`), where each tranche vests with a 12-month cliff and 48-month linear tail from its exercise month (same-month exercises merge; entitlement floors per tranche). `MAX_MONTHS` stays 120 as the `month()` cap and maximum vesting horizon (exercise at m60 -> full at m120). `onProtocolBurn` formula is unchanged.
- `FounderPool.exerciseRedeem` previously added `monthCap`, `monthCapMonth`, and `exercisedInMonth` (now removed with the S5-flex redesign; storage layout is pre-deployment).
- `BurnEngine` holds back `maxSlippageBps` from the quote input (`effectiveIn`) so real PancakeSwap `exactOutputSingle` price impact does not demand more WBNB than `spend`. Unit mock tests alone did not catch this; the BSC fork integration test did. `ce9973a` added the TWAP clamp to the LP range and the `_quoteAtTick` overflow guards; the S5-flex commit only renames the two local `ratioX128` variables in `_quoteAtTick` (`ratioX128Out`/`ratioX128In`) to remove a compiler shadow warning (no logic change).
- `Bootstrap` delegates `BurnEngine` deployment to `BurnEngineDeployer` because inlining it pushed runtime above 24,576 bytes. `BurnEngine`'s address is predicted from the helper's nonce 1.
- `increaseObservationCardinalityNext` was removed from `Bootstrap`: PancakeSwap v3 writes every slot upfront, so 16,000 slots cannot fit in one transaction. Oracle growth is a separate chunked runbook in `DEPLOYMENT.md`.
- `ISwapRouter` targets the SwapRouter at `0x1b81...`, not the SmartRouter at `0x13f4...`.
- Allocation and parameters to review: 96% LP (960M) / 0.5% Redeem (5M) / 3.5% Commitment (35M), total 1B; FDV $50k deployment example; S5-flex locks (Redeem months 13..60 cumulative + expiry from m61, per-exercise cliff 12 + linear 48; Commitment cliff 36 + tranches 37..96 claimable from m37); Bootstrap `LP_AMOUNT`/`FOUNDER_POOL_AMOUNT` constants (960M/40M); E2 founder pay (OpsVault ≤40% cap) and E4 Tide POL are off-chain policies (OpsVault Safe) with no core contract code.
- Parameter generator fixes before freeze: token1 ticks are ceil-aligned (`75150..160350` for the $50k/$250M example) so effective FDV rounds down in both token orientations; `strikePerTokenWei` is derived from the effective launch tick (`108,751,725,172` wei at BNB $458), not the raw target price. At that strike the full 5,000,000 Redeem costs 0.54375862586 BNB. The Rust `tide_engine_quote` mirrors the v1.3 `effectiveIn` slippage headroom (Rust tools are maintained separately).
- `BurnEngine` constructor now rejects `startTime == 0`, `maxSlippageBps == 0`, and a code-less `pool` (in addition to the earlier checks); `ce9973a` also hardens `Bootstrap` guards. These are kept.

## Test matrix and evidence

| Layer | Command | Current result |
|---|---|---|
| Unit + invariant tests | `forge test` | 122 unit test functions + 4 invariant suites (11 invariant functions) passing at the S5-flex + 4% commit; `forge test` reports **126 passed, 0 failed, 5 skipped** (131 total) without fork env |
| Format + CI | `forge fmt --check`; GitHub Actions `CI` | Clean at `15caea0`; CI run `52989188236` on `15caea0`: **success** (fmt, build --sizes, test) |
| BSC fork tests | `RUN_FORK_TESTS=1 BSC_RPC_URL=<BSC RPC> forge test --match-path "test/fork/*" -vv` | **5 passed, 0 failed, 0 skipped at `15caea0`** (Codespace, 31 Dec 2026, `BSC_RPC_URL=https://bsc-dataseed.binance.org`; publicnode returned Cloudflare 403): Bootstrap (deploy gas 10,030,194), OracleGrowth (chunks 1→501→502; 11,155,617 then 56,349 gas), 3 integration (month 37 / epoch 159 settlement + first tranche 583,333.333333333333333333 + BP1 + month-96 full vest/claim; below-minSpend retry; breaker skip) |
| Keeper dry-run | `tideseal-keeper --pool <pool> grow-oracle --target-cardinality 16000 --dry-run` | 500-slot chunk: 11,240,932 gas estimate; 32 chunks: 359,709,824 (tools repo, unchanged by this commit) |
| Static analysis | Slither 0.11.6 | **Rerun at `15caea0`**: 105 results / 20 detector classes (5 High-impact / 32 Medium / 29 Low / 39 Informational); **no High-confidence High or Medium**. 5 High-impact results are Medium-confidence false positives/known patterns (weak-prng on `_meanTick` floor modulo, incorrect-exp on OZ `Math.mulDiv`, 3 reentrancy-balance on lock-guarded `BurnEngine.settleEpoch`). FounderPool/FounderLock results are benign (`incorrect-equality` on intentional month-key merge, `divide-before-multiply` on unchanged BP1 floor order, `reentrancy-no-eth` on custom-locked functions, `uninitialized-local` default zero, bounded `costly-loop`, `timestamp`). Earlier run at `a981508`: 65 results / 14 classes. Aderyn retired upstream (binaries withdrawn 13 Nov 2026) and was not run |
| Invariants/fuzz | `test/invariant/*.t.sol` | FeeRouter + FounderPool/FounderLock + BurnEngine + Bootstrap invariants (4 suites / 11 invariant functions): each invariant function executes 64 runs of 64 calls (4,096 calls total, 0 reverts). FounderPool handler now adds `jumpMonths` so expiry (`m >= 61`) and full Commitment vesting (`m >= 96`) are reachable; FounderLock invariants add `redeemReleased <= redeemEntitlement`, tranche cap, zero Commitment before cliff, `lastVestMonth` in [36, 96], and `redeemRemaining + redeemExercised <= 5M`. Bootstrap handler covers one-shot/atomicity, invalid configs, non-deployer/replay attempts, post-deploy params/balances (40M FounderPool / 960M LP), and no-admin-selector invariants. Unit suite also includes 3 fuzz tests (512 runs each) |
| Spec-to-code review | Internal read-only review | PASS WITH NOTES on spec v1.4; S5-flex re-review pending before freeze |
| Independent review | External or grant-funded human review | Pending (Gate 0) |

D-08 coverage added at commit `4d93f37` (test-only, `src/` unchanged) and extended for S5-flex:
- Bootstrap: stateful `BootstrapInvariantTest` (4 invariant functions) + 11 unit tests covering predicted CREATE addresses, dust burn, 960M LP / 40M FounderPool split, one-shot `AlreadyDone`/`NotDeployer`, invalid config kinds, atomic revert on wrong tick / rogue `BurnEngineDeployer` / mint revert / zero liquidity with successful retry, and no admin selectors.
- Reentrancy: 13 explicit tests. `FeeVault.collect` (router callback + NPM callback), `FeeRouter.route` (malicious TSEA burn callback + malicious WBNB transfer callback), `BurnEngine.settleEpoch` (swap-router callback + `FounderPool.onProtocolBurn` callback), `FounderPool.exerciseRedeem`/`onProtocolBurn` (FounderLock `notifyCommitment`/`notifyRedeem` callback + FeeRouter `route` callback; exercise now at month 13 and month 37 to match S5-flex), `FounderLock.claimRedeem`/`claimCommitment` (callback-bearing token and malicious pool `sync` callback; commitment claims at month 37).
- FeeVault junk NFT / recipient squat: junk NFT sent to the vault is not collected; junk NFT pre-sent to the predicted vault address does not squat the immutable `tokenId` binding; junk NFT cannot be approved, transferred, or swept.
- Both orientations: `DeploymentParamsTest` (tick, sqrtPriceX96, strike, effective FDV for TSEA = token0 and token1), `BurnEngineOrientationTest` (identical exact buy/amountInMax/baseline in both orientations; breaker skips on normalized rise and buys on fall in both), and `QuoteMathTest` (quote-math overflow/rounding harness for `ce9973a`).
- BurnEngine: exact `effectiveIn`/`amountInMax` assertion, delta=0 and exact grace boundary, expired epoch with existing baseline preserved, multi-epoch latest-only settlement, `OutputMismatch` (under/over delivery), `SpentTooMuch` (siphoning token), TWAP clamp, constructor guards.
- FounderPool/FounderLock (S5-flex): 44 tests in `test/FounderPool.t.sol`. Cumulative eligibility boundaries (m0..12 zero, m13 `5M/48`, m24 `5M/4`, m36 `5M/2`, m47, m59, m60+ full `5M`) and monotonicity; `OverQuota` before m13 and above cumulative eligibility; carry-forward after skipped months at m24/m25/m36/m37/m59/m60; full exercise at m60 split into two calls; `WindowClosed` at m61; expiry `NotExpired` at m60, burn at m61 with partial/no/full exercise and Commitment untouched and fully vesting at m96; BP1 exact S5-flex example at month 37 (`x`/`xT`/`xK`/`T'`/`K'`/`P'`/`S'` exact for 5M/35M), BP1 at m60, at m100 (Redeem only), after expiry (Commitment only), zero-burn and empty-pool no-ops, bad-supply reverts; Commitment month-by-month sync for m37..120 against an independent helper, first tranche at m37 (`583,333.333333333333333333`), full at m96, idempotent sync, large jump, claim at m37/m38/m96 with no double claim; per-tranche Redeem vesting boundaries for exercises at m13, m24, m60, same-month merge (60-wei floor proof), multi-month sums, no over-release, full 5M by m120, 48-tranche cap via isolated mock pool, and direct Commitment cliff at m36 vs m37.

Fork evidence from the full pass on the S5-flex + 4% commit `15caea0` (31 Dec 2026, Codespace, `BSC_RPC_URL=https://bsc-dataseed.binance.org`; 5 passed / 0 failed):
- `Bootstrap.fork.t.sol`: deploy gas 10,030,194; predicted CREATE addresses, token, 40,000,000 FounderPool seed (Redeem 5M + Commitment 35M), FeeVault owner, pool tick, LP liquidity, dust burn, and zero-fee collect verified; `NotDeployer`/`AlreadyDone` checked after a real deployment.
- `OracleGrowth.fork.t.sol`: 1 → 501 → 502 chunks; first 500-slot chunk 11,155,617 gas; second 1-slot chunk 56,349 gas; first swap bumps actual cardinality to 502; 1-hour `observe` succeeds after a second swap.
- `Integration.fork.t.sol`: 3/3 passing. Fee flow from a 140 WBNB swap (0.238 WBNB LP fees at the 68% LP share), routed 90/5/3/2; settlement at month 37 / epoch 159 on a real Pool and SwapRouter with the first Commitment tranche (35M/60 = 583,333.333333333333333333) synced before BP1; BP1 split, full vest at month 96 (remaining post-BP1 Commitment) and founder claim verified; below-minSpend wait/retry and circuit-breaker skip after a >487-tick rise verified. (The earlier run on `4d93f37` reported deploy gas 9,757,571 and month-1 / epoch-5 settlement under the superseded 97/1/2 schedule.)

## Audit deliverables and Gate 0 exit criteria

The review should produce a written report over the frozen commit with severity labels (Critical / High / Medium / Low / Informational) and a fix review for non-informational findings. Gate 0 closes only when:

- No Critical or High finding remains open.
- Every Medium/Low finding has a fix or a written, dated acceptance rationale.
- The final commit hash is recorded in `docs/DEPLOYMENT.md` and on the TIDESEAL Roadmap.
- The deployment commit equals the audited commit (no post-audit edits without re-review).
- Audit funding/LOI, ownership map, FeeVault verification, deployment simulation, and the three Safe signer addresses are published.
