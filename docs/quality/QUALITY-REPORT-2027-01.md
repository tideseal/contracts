# Quality report — 1 January 2027

> **Disclaimer.** This document is an **internal automated / AI-assisted review** of the frozen candidate at `fe5f56d`. It is **not** an independent audit, not a security guarantee, and not a substitute for a human auditor. The contracts are **not independently audited and not deployed**. This write-up does not change the project status in `docs/SECURITY.md`.

| Field | Value |
|---|---|
| Repository | `tideseal/contracts` |
| Reviewed commit | `fe5f56d` (`main`, docs-only after code `659eb2a`) |
| Frozen audit scope | `src/`, `script/Deploy.s.sol`, `script/DeployLib.sol` — documented here, **not modified** |
| Review date | 1 January 2027 |
| Review type | Internal automated / AI-assisted quality and static-analysis triage |
| Independent audit | Not started (Gate 0 still open) |

This pull request adds documentation only. Findings in frozen code are recorded, not patched.

---

## 1. Executive summary

Local runs on `fe5f56d` reproduced the known test and Slither baselines and produced a first full Aderyn triage.

| Check | Result |
|---|---|
| `forge test` | **154 passed, 0 failed, 5 skipped** (159 total; fork tests skip without `RUN_FORK_TESTS`) |
| `forge coverage --keep-optimizer` (fork tests skipped) | **74.23%** lines, **74.68%** statements, **50.61%** branches, **84.02%** functions (whole tree) |
| `src/` only (same run) | **85.87%** lines (383/446), **86.91%** statements, **69.33%** branches, **97.37%** functions |
| Slither 0.11.6 | **74 results / 17 classes** — matches the known baseline |
| Aderyn 0.6.8 (`--src src`) | **2 High / 6 Low** issue classes — matches the CI report on the contributor-readiness branch |

**Static-analysis triage (25 classes):** **1 true positive**, **12 false positives**, **12 accepted-by-design**. The single true positive is Aderyn L-5 (missing event on `BurnEngineDeployer.deployBurnEngine`), Informational. Neither Aderyn High is an exploitable High after manual review (see §5).

**Manual review** of Bootstrap deploy, `FeeVault.collect`, `BurnEngine.settleEpoch`, FounderPool Redeem/Commitment, and tick/price math found **no new Critical or High**. One **Low** rounding issue is real: `FounderPool.exerciseRedeem` floors `amount * strike / 1e18`, so a founder-only call of up to `9,195,256` wei of TSEA can succeed at `msg.value == 0` under the launch strike. One **Informational** item: forced BNB sent to `FounderPool` has no rescue path. The previously documented residual Medium (spot-price push that makes settlement fail closed) is unchanged and remains a known limitation.

**Fuzz / invariant gaps** are listed in §6. Cheap property tests for those gaps are on branch `fix/post-audit-fuzz-gaps` **for a later audit scope**. That branch is not part of this pull request.

**Tools repo (`tideseal/tools`)** facts supplied for this review: PR #4 CI green; clippy clean; 45 tests pass; llvm-cov 69.52% lines / 75.37% regions (keeper and report RPC paths least covered); RUSTSEC-2026-0387 in transitive `crypto-bigint` 0.5.5 via alloy/k256 is ignored with a reason, not fixed; unmaintained warnings for `chrono`, `derivative`, and `paste`. See §8.

---

## 2. Scope, method, and commands

Reviewed on `main` at `fe5f56d` with Foundry v1.11.0, Solidity 0.8.30, optimizer 200, `via_ir = true`, EVM `cancun`.

```bash
forge test
forge coverage --keep-optimizer --skip "test/fork/**" --report summary
forge test --gas-report --skip "test/fork/**"
forge build --sizes
slither . --exclude-dependencies --filter-paths "test/"
aderyn . --src src --output reports/aderyn-report.md
```

Slither flags match the frozen-candidate baseline (`--exclude-dependencies --filter-paths "test/"`). Aderyn 0.6.8 was built from the last source tag because official binaries were withdrawn. Coverage and gas used `--skip "test/fork/**"` so the numbers match the contributor CI jobs.

Methodology: Trail of Bits building-secure-contracts workflow (Slither, then properties, then manual review of DeFi/oracle paths), Slither detector triage (true positive / false positive / accepted-by-design), and a Pashov-style manual pass over access control, math, invariants, and external calls. Every Slither class and every Aderyn class was read against the source.

Out of scope for code changes: `src/`, `script/Deploy.s.sol`, `script/DeployLib.sol`, and existing tests.

---

## 3. Coverage

`forge coverage --keep-optimizer` keeps optimizer and `viaIR`, so some lines or branches can be missed or merged. Fork tests were skipped.

### 3.1 Whole-tree totals

| Metric | Covered | Total | Percent |
|---|---:|---:|---:|
| Lines | 1,054 | 1,420 | 74.23% |
| Statements | 1,540 | 2,062 | 74.68% |
| Branches | 247 | 488 | 50.61% |
| Functions | 142 | 169 | 84.02% |

The whole-tree line figure is pulled down by `script/Deploy.s.sol` at **0.00%** (the Foundry script entry points are not executed by `forge test`) and by test/mocks.

### 3.2 Per-file table (production + deploy)

| File | Lines | Statements | Branches | Functions |
|---|---|---|---|---|
| `script/Deploy.s.sol` | 0.00% (0/91) | 0.00% (0/123) | 0.00% (0/21) | 0.00% (0/5) |
| `script/DeployLib.sol` | 82.33% (205/249) | 77.59% (419/540) | 30.19% (32/106) | 88.89% (16/18) |
| `src/Bootstrap.sol` | 86.15% (56/65) | 83.62% (97/116) | 62.07% (18/29) | 100.00% (3/3) |
| `src/BurnEngine.sol` | 80.87% (93/115) | 85.29% (174/204) | 64.00% (16/25) | 100.00% (5/5) |
| `src/BurnEngineDeployer.sol` | 87.50% (7/8) | 75.00% (6/8) | 66.67% (2/3) | 100.00% (2/2) |
| `src/FeeRouter.sol` | 88.24% (30/34) | 91.67% (44/48) | 100.00% (9/9) | 100.00% (2/2) |
| `src/FeeVault.sol` | 83.33% (20/24) | 86.49% (32/37) | 80.00% (4/5) | 100.00% (2/2) |
| `src/FounderLock.sol` | 90.28% (65/72) | 89.47% (85/95) | 66.67% (14/21) | 91.67% (11/12) |
| `src/FounderPool.sol` | 83.84% (83/99) | 83.22% (119/143) | 66.67% (20/30) | 100.00% (9/9) |
| `src/TSEA.sol` | 100.00% (4/4) | 100.00% (2/2) | N/A (0/0) | 100.00% (2/2) |
| `src/libraries/TickMath.sol` | 100.00% (25/25) | 100.00% (65/65) | 75.00% (21/28) | 100.00% (1/1) |
| **`src/` subtotal** | **85.87% (383/446)** | **86.91% (624/718)** | **69.33% (104/150)** | **97.37% (37/38)** |

Least-covered production surfaces: `BurnEngine` lines/branches (settleEpoch revert and no-op paths), `DeployLib` branches (validation matrix), `Deploy.s.sol` (script not entered by unit tests), and `FounderLock` branches (tranche-loop edges). `src/` function coverage is 37/38; the missing function is on `FounderLock` (likely an unused public getter path under the coverage instrumentation).

---

## 4. Gas hotspots

From `forge test --gas-report --skip "test/fork/**"`. Maxima mix successful calls with cheap reverts, so **max** is the useful hotspot number.

| Contract | Function | Min | Avg | Max | Calls | Notes |
|---|---|---:|---:|---:|---:|---|
| `Bootstrap` | `deploy` | 24,356 | 72,878 | **5,041,035** | 1,735 | One-shot deploy; max is a successful mock deploy |
| `BurnEngine` | `settleEpoch` | 26,638 | 43,974 | **381,299** | 726 | Buy path; mock router, not a fork of the Pancake pool |
| `FeeVault` | `collect` | 60,428 | 241,795 | **264,622** | 279 | Collect + `route()` |
| `FounderPool` | `exerciseRedeem` | 26,721 | 143,175 | **371,988** | 205 | Sync + wrap BNB + route + lock notify |
| `FounderPool` | `onProtocolBurn` | 27,225 | 69,021 | **221,678** | 337 | Sync + BP1 burn |
| `FounderPool` | `burnExpiredRedeem` | 31,340 | 43,137 | **216,703** | 449 | Sync then Redeem burn |
| `FounderPool` | `sync` | 29,256 | 39,521 | **143,733** | 769 | Up to 60 Commitment months |
| `FounderLock` | `claimCommitment` | 21,757 | 75,060 | **203,373** | 209 | Syncs pool first |
| `FounderLock` | `claimRedeem` | 21,337 | 67,566 | **104,210** | 335 | Loops ≤48 tranches |
| `FeeRouter` | `route` | 39,596 | 90,761 | **169,764** | 4,359 | Burn TSEA + 4-way WBNB split |
| `BurnEngineDeployer` | `deployBurnEngine` | 26,026 | 26,026 | 26,026 | 608 | CREATE of BurnEngine; instrumentation under-reports CREATE |

### Deployed runtime bytecode size

Re-derived with `forge build --sizes` at `fe5f56d` (Foundry v1.11.0). These are **deployed runtime bytecode sizes**, matching the README table. All are under the EIP-170 limit of 24,576 bytes.

| Contract | Deployed runtime bytecode size (B) | Runtime margin (B) |
|---|---:|---:|
| `Bootstrap` | 20,258 | 4,318 |
| `BurnEngine` | 7,716 | 16,860 |
| `BurnEngineDeployer` | 9,913 | 14,663 |
| `FeeRouter` | 1,919 | 22,657 |
| `FeeVault` | 1,125 | 23,451 |
| `FounderLock` | 2,848 | 21,728 |
| `FounderPool` | 4,068 | 20,508 |
| `TSEA` | 1,744 | 22,832 |

**Correction.** An earlier draft of this section mixed initcode and `forge test --gas-report` “Deployment Size” figures (for example Bootstrap 20,304 B, which is the initcode size, not the deployed runtime size). Those earlier figures have been corrected to the `forge build --sizes` runtime column above.

Fork evidence already recorded in `docs/AUDIT-SCOPE.md` remains the BSC-fork reference (Bootstrap deploy ~17.0M gas). This local gas report uses mocks.

---

## 5. Static-analysis triage

Classification key:

- **TP** — detector is right and the issue is real (severity noted).
- **FP** — detector misfired or the claimed bug cannot occur.
- **By design** — the pattern is real and intentional; changing it is not warranted for this freeze.

### 5.1 Counts

| Source | Classes | TP | FP | By design |
|---|---:|---:|---:|---:|
| Slither 0.11.6 | 17 | 0 | 10 | 7 |
| Aderyn 0.6.8 | 8 | 1 | 2 | 5 |
| **Total** | **25** | **1** | **12** | **12** |

Slither impact mix (unchanged baseline): 4 High/Medium, 3 Medium/High, 20 Medium/Medium, 29 Low/Medium, 16 Informational/High, 2 Informational/Medium.

### 5.2 Slither classes (every class)

| Class | Impact | n | Verdict | Justification | Code |
|---|---|---:|---|---|---|
| `weak-prng` | High | 1 | FP | `_meanTick` uses `%` for Uniswap-style floor-toward-−∞ of a TWAP tick delta, not randomness. | `src/BurnEngine.sol` `_meanTick` L232–239 |
| `reentrancy-balance` | High | 3 | FP | `settleEpoch` holds `_lock = 2` across the swap; post-swap checks use local `desiredOut` / `amountInMax` / balance deltas. Reentrancy tests cover router and FounderPool callbacks. | `src/BurnEngine.sol` `settleEpoch` L128–229 |
| `divide-before-multiply` | Medium | 5 | By design | Floor steps are intentional: epoch index, spend bps, fee/slippage haircut, BP1 `x` then `xT`, TickMath `>> 128`. | `BurnEngine.sol` L134–183; `FounderPool.sol` L190–193; `TickMath.sol` L35–37 |
| `incorrect-equality` | Medium | 3 | By design | `desiredOut == 0` and `liquidity == 0` are exact empty-result guards; `redeemTranches[i].month == m` is the same-month merge key. | `BurnEngine.sol` L186; `Bootstrap.sol` L250; `FounderLock.sol` L138 |
| `reentrancy-no-eth` | Medium | 5 | FP | Custom `_lock` / `nonReentrant` is held across the flagged calls; Slither does not treat that lock as OpenZeppelin `nonReentrant`. | `FeeVault.collect`, `FeeRouter.route`, `BurnEngine.settleEpoch`, `FounderPool.onProtocolBurn`, `FounderLock.claimCommitment` |
| `uninitialized-local` | Medium | 5 | FP | Solidity 0.8 zero-initializes `uint256` locals; `route()` assigns the four split variables when `wbnbBal > 0`, and a zero balance correctly emits zeros. `entitled` starts at 0 before the tranche loop. | `FeeRouter.sol` L68–71; `FounderLock.sol` L107 |
| `unused-return` | Medium | 5 | By design | Only the needed tuple fields are kept (`slot0` price/tick, mint `tid`/`liquidity`, `observe` tick cumulatives). Swap input/output is checked with balance deltas, not the router return. | `Bootstrap.sol` L200, L234; `BurnEngine.sol` L152, L200; `FeeVault.sol` L45 |
| `missing-zero-check` | Low | 2 | FP | `token0`/`token1` are read from `NPM.positions` after owner/pair/fee checks, not taken from caller input. Constructor already rejects zero NPM/router/TSEA/WBNB. | `src/FeeVault.sol` L32–50 |
| `reentrancy-benign` | Low | 7 | FP | Same custom locks / one-shot `done = true` before Bootstrap external calls. FounderPool writes after `_sync` are inside `nonReentrant`. | `FounderPool`, `FounderLock.claimCommitment`, `Bootstrap.deploy` |
| `reentrancy-events` | Low | 5 | FP | Events after locked external calls; a reentrant caller cannot re-enter the locked function. Event order is not a fund-safety property here. | `FeeRouter`, `FeeVault`, `FounderLock`, `Bootstrap`, `BurnEngine` |
| `timestamp` | Low | 15 | FP | Detector flags ordinary comparisons (`liquidity == 0`, tick clamps, month caps). Real `block.timestamp` schedule checks are the protocol clock (30-day months, 7-day epochs) and are accepted. | `month()`, `settleEpoch`, eligibility/expiry |
| `pragma` | Info | 1 | FP | Mixed pragmas come from OpenZeppelin `>=0.6.2` / `^0.8.20` files; project sources are pinned `0.8.30`. | `lib/openzeppelin-contracts/...`; `src/*.sol` |
| `costly-loop` | Info | 1 | By design | `notifyRedeem` scans ≤48 tranches and writes `redeemTotal` on the merge path; bound is `MAX_REDEEM_TRANCHES`. | `src/FounderLock.sol` L134–149 |
| `cyclomatic-complexity` | Info | 2 | By design | TickMath is the Uniswap bit-decomposition; `Bootstrap.deploy` is a one-shot wiring function kept under EIP-170 via `BurnEngineDeployer`. | `TickMath.sol` L12–41; `Bootstrap.sol` L129–268 |
| `missing-inheritance` | Info | 5 | By design | Local interfaces exist for callers; implementations match the selectors. Inheritance is optional and would not change runtime checks. | `TSEA`, `FeeRouter`, `FounderPool`, `FounderLock`, `BurnEngineDeployer` |
| `naming-convention` | Info | 8 | By design | Immutables `TSEA`, `WBNB`, `NPM` are ticker/role names used consistently in docs and tests. | `FeeRouter`, `BurnEngine`, `FeeVault`, `FounderPool`, `FounderLock` |
| `too-many-digits` | Info | 1 | FP | `0x1000…000` is the Uniswap TickMath Q128.128 identity, not a magic protocol parameter. | `src/libraries/TickMath.sol` L16 |

### 5.3 Aderyn Highs — careful manual review

#### H-1: Contract locks Ether without a withdraw function

- **Where:** `src/FounderPool.sol` contract declaration; payable entry is `exerciseRedeem` L217.
- **What Aderyn saw:** a payable function and no `withdraw`.
- **Manual trace:** `exerciseRedeem` requires `msg.value == cost`. When `cost > 0`, the full `msg.value` is wrapped with `WBNB.deposit{value: cost}()` and forwarded to `FeeRouter`. When `cost == 0`, the function requires `msg.value == 0`, so the payable path does not retain ETH. There is no `receive`/`fallback`, so a plain BNB transfer reverts. The only leftover-ETH case is **forced** BNB (`selfdestruct` / coinbase), which the contracts intentionally cannot rescue (`docs/SECURITY.md`: no admin or rescue).
- **Verdict:** **accepted-by-design** as an Aderyn High. Residual **Informational** note I-01 below. Not an exploitable lock of user funds.

#### H-2: Reentrancy: State change after external call (25 instances)

Aderyn flags any state write after a call, including `STATICCALL` views (`balanceOf`, `totalSupply`, `slot0`, `ownerOf`) and the unlock `_lock = 1`.

Reviewed groups:

| Group | Instances (approx.) | Why it is not an exploitable reentrancy |
|---|---|---|
| `Bootstrap.deploy` | create/init pool, `slot0`, helper deploy, mint, `ownerOf` | `done = true` is set **before** external calls (L145). A reentrant `deploy` hits `AlreadyDone`. Deployer-only. Canonical NPM/TSEA have no callback into Bootstrap. `deploy` is atomic: a revert rolls back `done`. |
| `BurnEngine.settleEpoch` | `observe`, balances, swap, burn, `onProtocolBurn` | `_lock` set at L129–130, cleared at L228. Reentrancy tests: `test_SettleEpochReentrancyFromSwapRouterBlocked`, `test_SettleEpochReentrancyFromFounderPoolBlocked`. |
| `FeeVault.collect` / constructor | `ownerOf`, `positions`, `NPM.collect`, `route` | Constructor writes immutables once. `collect` holds `_lock` across collect+route. Tests cover NPM and router callbacks. |
| `FeeRouter.route` | `balanceOf`, `burn`, WBNB transfers | `_lock` held; TSEA `burn` has no hook. Tests cover malicious burn/transfer callbacks. |
| `FounderLock.claimCommitment` | `pool.sync()` then `commitmentClaimed` | Lock held; `sync` is FounderPool `nonReentrant`. Callback tests exist. |
| `FounderPool.onProtocolBurn` | `_sync`, `totalSupply`, `balanceOf` | `nonReentrant`; TSEA views have no callback. `_sync` notifies FounderLock, which cannot re-enter pool mutators. |

- **Verdict:** **false positive** as a High. Checks-effects-interactions is not literal (effects after interactions) but reentrancy is blocked by locks, one-shot `done`, and hook-free TSEA. No new reentrancy path was found.

### 5.4 Aderyn Lows

| ID | Class | Verdict | Justification | Code |
|---|---|---|---|---|
| L-1 | Costly operations inside loop | By design | Same ≤48 scan as Slither `costly-loop`. | `FounderLock.notifyRedeem` L137 |
| L-2 | Large numeric literal | FP | Style only (`BPS = 10_000`). | `BurnEngine.sol` L25; `FeeRouter.sol` L16 |
| L-3 | Literal instead of constant | By design | Tick spacing 50, TickMath hex constants, Q-shifts. Extracting constants would not change behaviour. | `Bootstrap.sol` L138–139; `BurnEngine._quoteAtTick`; `TickMath.sol` |
| L-4 | Missing inheritance | By design | Same as Slither `missing-inheritance`. | `BurnEngineDeployer`, `FeeRouter`, `FounderLock`, `FounderPool` |
| L-5 | State change without event | **TP (Informational)** | `used = true` is not emitted. Off-chain watchers can still read `used()`. Not a fund-safety bug. | `BurnEngineDeployer.deployBurnEngine` L24–46 |
| L-6 | Unchecked return | By design | `exactOutputSingle` return is ignored; spent/received are checked against balances (`SpentTooMuch` / `OutputMismatch`). | `BurnEngine.sol` L200–217 |

---

## 6. Fuzz and invariant gap analysis

Current suite: 4 fuzz tests (`TSEA.burn`, `FeeVault.collect`, `FeeRouter.route`, `DeployLib.strikeAtTick`) and 4 invariant suites / 11 invariant functions (FeeRouter, FounderPool/Lock, BurnEngine, Bootstrap), 64×64, 0 reverts.

### 6.1 State transitions and properties that lack fuzz or invariants

| Area | What is tested today | Gap |
|---|---|---|
| Redeem eligibility | Unit loop m=0..12 and selected months; monotonicity is **not** fuzzed | No fuzz that `redeemEligibility(m)` never decreases and never exceeds 5,000,000e18 for arbitrary `m` |
| Redeem cost rounding | Exercises use amounts whose cost is ≥ 1 at the test strike | No test that `cost == 0` is reachable for dust `amount` at the **launch** strike |
| Redeem vesting numerator | Boundary unit tests | No fuzz that `redeemUnlockNumerator(k)` is monotonic and ≤ 48 |
| Commitment `_sync` | Month-by-month unit test and invariant `lastVestMonth ∈ [36,96]` | No fuzz that a jump-sync equals iterative monthly sync (oracle property) |
| BP1 | Exact examples and invariant solvency | No fuzz of `onProtocolBurn` over random `(B, T, K)` with an independent formula check |
| FeeVault | Fuzz collect amounts; junk-NFT units | No invariant that `tokenId` / NFT owner cannot change after construction |
| BurnEngine spend caps | Unit tests for 25% / 2 WBNB / 5M output | Invariants check supply, WBNB conservation, epoch monotonicity — **not** `spent ≤ min(25% reservoir, 2 WBNB)` or `desiredOut ≤ 5e6` on every successful settle |
| BurnEngine breaker / expiry | Unit tests | Invariant handler can settle, but no invariant that expiry leaves `lastTseaTick` / `lastTwapSet` unchanged |
| TickMath / quote | Boundary and high-ratio unit tests; strike fuzz | No fuzz that `getSqrtRatioAtTick` is monotonic, or that `_quoteAtTick` is monotonic in tick for a fixed amount |
| Bootstrap | Strong invariant suite | `Deploy.s.sol` itself is 0% covered by `forge test` |
| FounderLock claims | Unit + lock accounting invariant | No fuzz that `claimableRedeem + redeemReleased == redeemEntitlement` after random claim sequences |
| Cross-contract | Reentrancy units | No invariant that FeeVault never holds TSEA/WBNB after `collect` |

### 6.2 Proposed new tests (names + property)

These are **not** added in this docs PR. Cheap ones are implemented on `fix/post-audit-fuzz-gaps` for a later audit scope.

| Proposed test | Property |
|---|---|
| `testFuzz_RedeemEligibilityMonotonicAndCapped` | For `m` and `m+1`, eligibility never decreases and never exceeds `INITIAL_REDEEM`. |
| `testFuzz_RedeemUnlockNumeratorMonotonic` | `redeemUnlockNumerator(k)` is non-decreasing and ≤ 48. |
| `test_RedeemDustAmountHasZeroCostAtLaunchStrike` | At strike `108_751_725_172`, amount `9_195_256` costs 0 and amount `9_195_257` costs 1. |
| `testFuzz_TickMathSqrtRatioMonotonic` | `getSqrtRatioAtTick(t) < getSqrtRatioAtTick(t+1)` inside `[MIN_TICK, MAX_TICK)`. |
| `testFuzz_QuoteAtTickMonotonicInTick` | For fixed amount and token order, quote moves monotonically with tick. |
| `testFuzz_Bp1SplitMatchesIndependentFormula` | Random `(B, redeemRemaining, commitmentUnvested)` matches `x = P*B/(S-P)`, `xT = floor(x*T/P)`, `xK = x-xT`. |
| `invariant_FeeVaultNftCustody` | After deploy, `NPM.ownerOf(tokenId) == FeeVault` and vault TSEA/WBNB balances stay 0 after collect. |
| `invariant_BurnEngineSpendAndOutputCaps` | On every successful settle, spent ≤ min(25% pre-settle reservoir, 2 WBNB) and burned TSEA ≤ 5,000,000e18. |
| `invariant_ExpiryPreservesTwapBaseline` | An expired epoch does not change `lastTseaTick` or `lastTwapSet`. |
| `testFuzz_CommitmentSyncJumpEqualsIterative` | `sync()` after a jump to month `m` equals syncing each month 37..min(m,96). |
| `testFuzz_FeeRouterSplitExact` | Already present as `testFuzz_RouteSplit`; keep. |

---

## 7. Manual review — riskiest paths

Reviewed with the same gates as a finding triage: attack path, reachability, unprivileged trigger, material impact.

### 7.1 Bootstrap deploy flow

- Deployer-only, one-shot; `done = true` before CREATE/NPM calls; predicted nonces 1..5 plus helper nonce 1; pool tick and `sqrtPriceX96` checked; LP minted to predicted FeeVault; FeeVault constructor re-checks owner/pair/fee; dust burned.
- `amount0Min`/`amount1Min` are 0 (`Bootstrap.sol` L244–245). Acceptable inside the atomic deploy after the exact-price check; a sandwich of the whole deploy tx is an operational MEV issue already noted for the 3-tx script, not a silent wrong-price mint.
- Constructor of BurnEngine only checks the router has code; SmartRouter rejection lives in `DeployLib.validateConfig`. Documented.
- **Finding:** none new.

### 7.2 FeeVault collect

- Collect-only: immutable `tokenId`, recipient = FeeRouter, then `route()`. No transfer/approve/liquidity selectors (unit tests).
- Lock covers collect + route. Junk NFT cannot squat the binding.
- **Finding:** none new.

### 7.3 BurnEngine

- Epoch window, latest-only settlement, expiry without baseline update, breaker skip, minSpend retry, 25%/2 WBNB spend, 5M output cap, `effectiveIn` headroom, `amountInMax` ceil slippage, exact received amount, approval reset, fail-closed on `OLD`/swap/FounderPool revert.
- `sqrtPriceLimitX96 = 0`; protection is `amountInMax` plus spend cap.
- TWAP clamped to `[tickLower, tickUpper]` before pricing and breaker.
- Residual Medium spot-push fail-closed remains the documented known limitation (founder decision 1 Jan 2027). Not re-opened as a new finding.
- **Finding:** none new beyond that known limitation.

### 7.4 FounderPool Redeem / Commitment

- Eligibility, window, expiry, BP1, Commitment cliff/tranches, and FounderLock per-exercise vesting match the S5-flex docs and unit/invariant tests.
- `exerciseRedeem` updates ledgers, then pays, then transfers TSEA to the lock (checks-effects-interactions on the token ledger; payment uses the computed `cost`).
- **L-01 (Low)** — Redeem cost rounds down to zero for dust amounts. See §7.6.
- **I-01 (Informational)** — forced BNB on FounderPool cannot be rescued. See §7.6.

### 7.5 Tick / price math

- `TickMath.getSqrtRatioAtTick` is the Uniswap port; 100% line coverage; TickMath fuzz/unit tests cover both orientations and launch/upper snapshots.
- `_quoteAtTick` uses the high-ratio branch at `s > uint128.max`; `QuoteMath` tests cover ticks 443636/443637/887272.
- `_meanTick` floors toward −∞, matching Uniswap oracle library.
- **Finding:** none new.

### 7.6 Findings from this review

| ID | Severity | Title | Status |
|---|---|---|---|
| L-01 | Low | Redeem exercise cost floors to zero for amounts `< 9,195,257` wei at the launch strike | Documented; frozen code not changed. Optional later-scope fix: reject `amount > 0 && cost == 0`, or round cost up. |
| I-01 | Informational | Forced BNB on `FounderPool` has no rescue | Accepted: no admin/rescue by design. |
| I-02 | Informational | `BurnEngineDeployer.used` has no event (Aderyn L-5) | Documented. |
| M-known | Medium (known) | Spot-price push can make `exactOutputSingle` revert; epoch fails closed | Already accepted 1 Jan 2027; not a new finding. |

**L-01 detail.** `cost = (amount * strikePerTokenWei) / 1e18` (`FounderPool.sol` L229). Launch strike `108_751_725_172`. Then `9_195_256 * strike / 1e18 = 0` and `9_195_257 * strike / 1e18 = 1`. The founder can take `9_195_256` wei of TSEA per call for `msg.value == 0`. Eligibility still caps cumulative exercise. Draining 5,000,000 TSEA this way would take ~5.4×10^17 calls, so economic impact is dust; the formula still allows unpaid Redeem. Founder-only. Tests today use amounts whose cost is non-zero.

No Critical or High finding was confirmed.

---

## 8. Tools repository (reference facts)

These figures were supplied for this report and were not re-measured in this contracts checkout. `tideseal/tools` is reviewed separately from the Solidity freeze.

| Check | Status |
|---|---|
| Tools PR #4 CI | Green |
| `cargo clippy` | Clean |
| Tests | 45 passed |
| llvm-cov | 69.52% lines / 75.37% regions; keeper and report RPC paths least covered |
| RUSTSEC-2026-0387 | Transitive `crypto-bigint` 0.5.5 via alloy/k256; **ignored with a reason, not fixed** |
| Unmaintained crate warnings | `chrono`, `derivative`, `paste` |

---

## 9. Recommendations (priority order)

1. **Keep the freeze.** Do not patch `src/` or the deploy scripts on this candidate. Put any code or test follow-up on a later audit scope.
2. **Independent human audit** of `fe5f56d` (Gate 0). This report does not close Gate 0.
3. **L-01 (later scope):** decide whether zero-cost dust Redeem is accepted in writing or rejected in a post-audit revision (`cost == 0 && amount > 0` → revert). Tests for the rounding boundary are on `fix/post-audit-fuzz-gaps` for a later audit scope.
4. **Add the missing invariants/fuzz** in §6.2 on a later test-only change: BurnEngine spend/output caps, expiry baseline, FeeVault custody, BP1 formula fuzz, TickMath/quote monotonicity, Commitment jump-sync oracle.
5. **Raise `Deploy.s.sol` coverage** by executing the script in a non-broadcast Foundry test, without changing the frozen script.
6. **Branch coverage** on `BurnEngine` and `DeployLib` is the weakest production number; add revert-path tests rather than chasing 100% lines.
7. **Aderyn H-1/H-2** need no code change; keep the triage in the audit package so a later reviewer does not re-open them as High.
8. **Tools:** track RUSTSEC-2026-0387 until alloy/k256 move off `crypto-bigint` 0.5.5; improve keeper/report RPC coverage; plan replacements for unmaintained `chrono` / `derivative` / `paste` when convenient.
9. **Optional Informational:** emit an event from `BurnEngineDeployer.deployBurnEngine` in a later scope if indexers need it.

---

## 10. Follow-up branch (not this PR)

| Branch | Contents | PR |
|---|---|---|
| `fix/post-audit-fuzz-gaps` | Test-only additions under `test/` for the cheap properties in §6.2. No `src/` or deploy-script edits. | Not opened. **For a later audit scope.** |

---

## 11. Disclaimer (repeat)

This is an **internal automated / AI-assisted review**. It is **not** an independent audit. The system is **not independently audited and not deployed**. Static analysis, coverage, and this narrative can miss bugs. Gate 0 stays open until an independent review of the frozen commit is published.
