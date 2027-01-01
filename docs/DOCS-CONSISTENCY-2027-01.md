# Docs consistency check — 1 January 2027

> Status: docs-only review of `README.md` and `docs/` against the frozen candidate at `fe5f56d` (code `659eb2a`). This is not an independent audit. The contracts are not independently audited and not deployed. No TSEA token exists on mainnet. Gate 0 is open.

Reviewed commit: `fe5f56d`. Local re-run on that commit: `forge test` **154 passed, 0 failed, 5 skipped** (159 total); `forge fmt --check` clean; `forge build --sizes` runtime sizes match the README table.

Frozen files (`src/`, `script/Deploy.s.sol`, `script/DeployLib.sol`) and tests were not modified. Where code and docs disagree and the code looks wrong, the item is listed as a later-audit finding.

Signer-model wording is owned by open PRs #10 and #13 and was not edited here. If a row mentions Safes, the current decided wording is: each Safe has **3 to 5 owners** (founder + 2 to 4 independent signers), threshold **at least 2**, founder-required Safe Guard, no recovery timelock.

Open PRs avoided: #12 (CI + contributor docs), #13 (SEAL / signer docs), #14 (`docs/quality/QUALITY-REPORT-2027-01.md`). Open PR #11 is the local-fork deploy rehearsal used as evidence for the 888-wei dust and the tx2–tx3 `PoolTickMismatch` case.

## Counts

| Status | Count |
|---|---:|
| Consistent | 49 |
| Fixed in this PR | 10 |
| Code-vs-doc finding | 3 |
| Deferred to #10 / #13 | 1 |
| **Total rows** | **63** |

F01 is an accepted Known Risk (founder decision for PR #15): frozen code unchanged, flagged for the external auditor, impact bound at most `9,195,256` wei of TSEA per founder-only call. F02–F06 remain later-audit findings. F01–F03 were also documented in this PR (claim rows C19, C39, C40).

## Claim table

| ID | Claim | Docs | Code / evidence | Status |
|---|---|---|---|---|
| C01 | TSEA mints 1,000,000,000 once; no owner/mint/tax/blacklist/pause/proxy | README, TOKENOMICS, FAQ, SECURITY | `src/TSEA.sol` `TOTAL_SUPPLY = 1_000_000_000e18`; constructor `_mint`; only `burn(uint256)` | Consistent |
| C02 | Post-deploy `totalSupply()` is exactly 1,000,000,000 | README key facts, FAQ, TOKENOMICS, ARCHITECTURE diagram | `Bootstrap.deploy` burns leftover LP-mint dust; `DeployLib` allows `<= 1e6` wei; unit mock uses 921 wei; open PR #11 observed **888 wei** (`999999999999999999999999112`) | Fixed in this PR |
| C03 | Allocation 96% / 0.5% / 3.5% = 960M / 5M / 35M | README, TOKENOMICS, FAQ, AUDIT-SCOPE, DEPLOYMENT | `Bootstrap.LP_AMOUNT`, `FOUNDER_POOL_AMOUNT`; `FounderPool.INITIAL_REDEEM` / `INITIAL_COMMITMENT` | Consistent |
| C04 | Single-sided PancakeSwap v3 TSEA/WBNB, fee 2500, tick spacing 50 | README, TOKENOMICS, DEPLOYMENT, AUDIT-SCOPE | `Bootstrap.POOL_FEE = 2500`; tick `% 50`; `DeployLib.TICK_SPACING = 50` | Consistent |
| C05 | Token0 ticks -160350..-38250; token1 38250..160350 | README, TOKENOMICS, FAQ, DEPLOYMENT, AUDIT-SCOPE | `DeployLib.TOKEN0_TICK_LOWER/UPPER`; token1 derived by negation | Consistent |
| C06 | Launch strike `108,751,725,172` wei/TSEA; full 5,000,000 Redeem costs `0.54375862586` BNB | README, TOKENOMICS, ARCHITECTURE, DEPLOYMENT | `DeployLib.STRIKE_PER_TOKEN_WEI`; `5_000_000 * strike = 543758625860000000` wei | Consistent |
| C07 | Launch `sqrtPriceX96` `26127488260606905400530315` / `240248954387660391812425877369667`; upper strike `21,822,608,427,667,810` | TOKENOMICS, DEPLOYMENT, AUDIT-SCOPE | `test/DeployScript.t.sol`, `test/DeploymentParams.t.sol` | Consistent |
| C08 | Effective FDVs $49,808.29 launch and $9,994,754,659.87 upper at BNB $458 | README, TOKENOMICS, DEPLOYMENT | Deploy-script tests assert those figures | Consistent |
| C09 | TSEA-side fees 100% burned; WBNB 90/5/3/2 to BurnEngine/Ops/Bounty/Community; dust to BurnEngine | README, TOKENOMICS, FAQ, ARCHITECTURE, SECURITY | `FeeRouter.route`: `OPS_BPS=500`, `BOUNTY_BPS=300`, `COMMUNITY_BPS=200`, remainder to engine | Consistent |
| C10 | Pancake 68% LP share ≈ 0.17% effective; fork measures 0.238 WBNB on a 140 WBNB swap | TOKENOMICS, AUDIT-SCOPE | `140 * 0.0025 * 0.68 = 0.238` | Consistent |
| C11 | SwapRouter `0x1b81…eB14`; SmartRouter `0x13f4…Dd4` rejected | README, TOKENOMICS, SECURITY, DEPLOYMENT | `DeployLib.SWAP_ROUTER` / `SMART_ROUTER`; `SmartRouterNotAllowed` | Consistent |
| C12 | BurnEngine: 7-day epoch, 60-min TWAP, 30-min window, minSpend 0.05, 25% / 2 WBNB, 5M output, 1.5% slippage, 487-tick breaker, 300s deadline | TOKENOMICS, FAQ, ARCHITECTURE, DEPLOYMENT | `DeployLib` engine constants; `BurnEngine.settleEpoch` | Consistent |
| C13 | `TooEarly` before first boundary; `NothingToSettle` if `k <= lastFinalizedEpoch`; expiry after 1800s leaves baseline | TOKENOMICS, ARCHITECTURE | `BurnEngine.settleEpoch` | Consistent |
| C14 | Below-minSpend is a retryable no-op | TOKENOMICS, SECURITY, FAQ | `settleEpoch` returns when `spend < minSpend` | Consistent |
| C15 | `desiredOut == 0` is also a no-op | TOKENOMICS step 7 (was missing) | `BurnEngine.sol` returns when `desiredOut == 0` | Fixed in this PR |
| C16 | Spot-price push beyond slippage makes settlement fail closed | README, SECURITY, THREAT-MODEL, TOKENOMICS, DEPLOYMENT, ARCHITECTURE | `exactOutputSingle` reverts; epoch later expires; reservoir kept | Consistent |
| C17 | Redeem: founder-only, months 13..60, cumulative `floor(5e6e18 * (m-12) / 48)`, full at m>=60, `WindowClosed` after 60, expiry from month 61 | README, TOKENOMICS, FAQ, SECURITY, AUDIT-SCOPE | `FounderPool.exerciseRedeem` / `redeemEligibility` / `burnExpiredRedeem` | Consistent |
| C18 | Redeem cost `floor(amount * strike / 1e18)`; exact `msg.value` or `BadValue` | TOKENOMICS, SECURITY, AUDIT-SCOPE | `FounderPool.sol` L229–230 | Consistent |
| C19 | At launch strike, Redeem amounts `<= 9,195,256` wei cost 0 | previously undocumented | `9_195_256 * 108_751_725_172 / 1e18 = 0`; `9_195_257` costs 1. Founder-only. Tests use strike `1e12` | Fixed in this PR (docs). Founder accepted F01 as a Known Risk; frozen code unchanged; flagged for the external auditor |
| C20 | Commitment: cliff 36, 60 tranches months 37..96, first tranche `583,333.333333333333333333`, month-60 moved `13,999,999.999999999999999992` (8 wei dust) | TOKENOMICS, README, FAQ | `_sync` uses `K / (97 - j)`; `test/FounderPool.t.sol` | Consistent |
| C21 | FounderLock: per-exercise cliff 12 + linear 48; m13 → first unlock m26 / full m73; m60 → m73 / m120; max 48 tranches; same-month merge | README, TOKENOMICS, SECURITY, AUDIT-SCOPE | `FounderLock.redeemUnlockNumerator`, `MAX_REDEEM_TRANCHES = 48` | Consistent |
| C22 | BP1 `x = P*B/(S-P)`, `xT = floor(x*T/P)`, `xK = x-xT`; FounderLock untouched | TOKENOMICS, FAQ, ARCHITECTURE, SECURITY | `FounderPool.onProtocolBurn` | Consistent |
| C23 | BP1 worked example `x/xT/xK` and post-state figures | TOKENOMICS | `test_OnProtocolBurnS5FlexExampleExactly` uses freshly minted `S = 1e9` with no Bootstrap dust | Fixed in this PR (example now notes unit-test `S`) |
| C24 | Access control: founder-only exercise/claims; BurnEngine-only BP1; FounderPool-only notifies; Bootstrap deployer once | SECURITY permissions table | matching `OnlyFounder` / `OnlyBurnEngine` / `OnlyPool` / `NotDeployer` / `AlreadyDone` | Consistent |
| C25 | Events: `TidesealDeployed`, `FeesCollected`, `Routed`, `EpochSettled`/`Skipped`/`Expired`, `RedeemExercised`, `CommitmentVested`, `FounderPoolBurn`, `ExpiredRedeemBurned`, lock notify/claim events | TOKENOMICS / SECURITY (behaviour) | events declared in the matching contracts | Consistent |
| C26 | Core contracts have no admin, upgrade, proxy, or rescue | README, FAQ, SECURITY, THREAT-MODEL | no owner selectors; tests `*_NoAdmin*` | Consistent |
| C27 | `forge test` without fork env: 154 passed / 5 skipped; 150 unit functions; 4 invariant suites / 11 functions; 4 fuzz tests | README, SECURITY, AUDIT-SCOPE, DEPLOYMENT | local re-run on `fe5f56d` reproduced 154 / 0 / 5 | Consistent |
| C28 | Per-file unit counts (TSEA 9, FeeVault 14, FeeRouter 9, FounderPool/Lock 44, BurnEngine 18, Bootstrap 11, Orientation 4, DeploymentParams 3, Reentrancy 9, QuoteMath 2, Bounds 5, DeployScript 22) | README, SECURITY, DEPLOYMENT | `forge test --summary` | Consistent |
| C29 | SECURITY “13 explicit reentrancy tests” | SECURITY validation table | 9 in `Reentrancy.t.sol` + 2 FeeVault + 2 FeeRouter | Consistent |
| C30 | Runtime sizes Bootstrap 20,258; BurnEngine 7,716; BurnEngineDeployer 9,913; FeeRouter 1,919; FeeVault 1,125; FounderLock 2,848; FounderPool 4,068; TSEA 1,744 | README, DEPLOYMENT | `forge build --sizes` on `fe5f56d` | Consistent |
| C31 | Slither 0.11.6: 74 results / 17 classes, mix 4/3/20/29/16/2 | README, SECURITY, AUDIT-SCOPE, DEPLOYMENT | documented baseline; not re-run in this docs PR | Consistent |
| C32 | Fork suite 5/5 at `eafd1d2`; Bootstrap deploy gas 17,017,648; oracle first 500-slot chunk 11,692,840 | README, SECURITY, AUDIT-SCOPE, DEPLOYMENT evidence | recorded Codespace run; this docs PR did not re-run forks | Consistent |
| C33 | DEPLOYMENT oracle runbook table listed first-chunk gas 11,155,617 as the current figure | DEPLOYMENT runbook | 11,155,617 is the historical `15caea0` measurement; `eafd1d2` is 11,692,840 | Fixed in this PR |
| C34 | DEPLOYMENT checklist said a fork run observed 921 wei dust | DEPLOYMENT | 921 is the unit/mock fixture (`Bootstrap.t.sol`, `BootstrapFixture.sol`). Open PR #11 observed 888 wei | Fixed in this PR |
| C35 | Docs pointed at unpublished Slither log locations | README, SECURITY, AUDIT-SCOPE, DEPLOYMENT | those locations are not in this repository; main `a937e16` wording kept | Fixed in this PR |
| C36 | Three-tx broadcast is not atomic; pre-created wrong pool reverts `PoolTickMismatch` | DEPLOYMENT, AUDIT-SCOPE, ARCHITECTURE, THREAT-MODEL | `Bootstrap.deploy` checks tick/price; script `requirePoolAbsent` | Consistent |
| C37 | Front-run specifically between tx 2 and tx 3 poisons the predicted TSEA; recovery is a new nonce | previously incomplete | open PR #11: tx 3 reverts `PoolTickMismatch`, TSEA code size stays 0, recovery uses a new Bootstrap | Fixed in this PR |
| C38 | Founder EOA key loss locks the founder pool; no recovery timelock | README, FAQ, THREAT-MODEL, ARCHITECTURE | founder address immutable; no recovery role | Consistent |
| C39 | Forced BNB on FounderPool has no rescue | previously only generic “donations stuck” | no `receive`/`fallback`; payable `exerciseRedeem` requires `msg.value == cost` | Fixed in this PR (docs); finding F02 |
| C40 | `BurnEngineDeployer.used` has no event | previously undocumented | `used = true` with no event | Fixed in this PR (docs); finding F03 |
| C41 | FeeVault `collect()` is permissionless and only forwards the immutable `tokenId` | SECURITY, ARCHITECTURE, AUDIT-SCOPE | `FeeVault.collect` | Consistent |
| C42 | `route()` reverts if BurnEngine has no code | AUDIT-SCOPE | `FeeRouter.TargetHasNoCode` | Consistent |
| C43 | Observation cardinality is grown after deploy in 32×500 chunks to 16,000; `observe` `OLD` fails closed | DEPLOYMENT, SECURITY, THREAT-MODEL | Bootstrap comment; BurnEngine `observe` | Consistent |
| C44 | `verify(...)` is as-deployed-state only; token1 launch active liquidity is 0 | DEPLOYMENT, AUDIT-SCOPE | `DeployLib.verifyDeployment` comments and checks | Consistent |
| C45 | 23-field `DeployConfig` built from `DeployLib` constants | README, DEPLOYMENT, AUDIT-SCOPE | `Bootstrap.DeployConfig` has 23 fields | Consistent |
| C46 | Chain ID 56 required; `WrongChain` otherwise | DEPLOYMENT | `Deploy.s.sol` | Consistent |
| C47 | No presale, no public sale, not independently audited, not deployed | README, FAQ, SECURITY, TOKENOMICS | repository status; no deployment record | Consistent |
| C48 | E2 40% OpsVault start-of-month cap and E4 20% POL are off-chain | TOKENOMICS, SECURITY, DEPLOYMENT | no E2/E4 code in `src/` | Consistent |
| C49 | TWAP clamp to LP range; high-ratio quote branch | THREAT-MODEL, AUDIT-SCOPE | `BurnEngine._clampTick`, `_quoteAtTick` | Consistent |
| C50 | `MAX_MONTHS = 120`; `month()` uses 30-day months | TOKENOMICS, SECURITY | `FounderPool.MONTH`, `MAX_MONTHS` | Consistent |
| C51 | Invariant handler uses 64×64 and 0 reverts | README, SECURITY, AUDIT-SCOPE | local invariant suites completed with 0 reverts | Consistent |
| C52 | Historical `15caea0` figures (126 passed, old $250M range, 11,155,617 gas) labeled as superseded | DEPLOYMENT, AUDIT-SCOPE | still labeled historical | Consistent |
| C53 | Safe signer model | README, FAQ, SECURITY, TOKENOMICS, DEPLOYMENT, ARCHITECTURE, THREAT-MODEL, AUDIT-SCOPE | not in core `src/`; decided model lives in #10/#13: each Safe has 3 to 5 owners (founder + 2 to 4 independent signers), threshold at least 2 | Deferred to #10 / #13 |
| C54 | `DeployLib` NatSpec: “fork run observed 921 wei” | `script/DeployLib.sol` comment (frozen) | unit mock uses 921; open PR #11 observed 888 | Code-vs-doc finding F04 |
| C55 | FounderPool unit tests use strike `1e12`, not the launch strike | tests (frozen for this PR) | `test/FounderPool.t.sol` `STRIKE = 1e12`; zero-cost dust is unreachable at that strike | Code-vs-doc finding F05 |
| C56 | Founder key-loss / no-timelock trade-off documented | README, FAQ, THREAT-MODEL | immutable founder; no recovery | Consistent |
| C57 | Donations to FounderPool/FounderLock are surplus | SECURITY, THREAT-MODEL | solvency invariant excludes unsolicited donations | Consistent |
| C58 | LP cannot be withdrawn from FeeVault | TOKENOMICS, FAQ, SECURITY | no transfer/approve/liquidity selectors | Consistent |
| C59 | README contracts table “fixed 1,000,000,000 supply” | README contracts table | true of the mint; post-deploy dust is covered in key facts after this PR | Consistent |
| C60 | Architecture deployment sequence burns dust | ARCHITECTURE | `Bootstrap.deploy` dust burn | Consistent |
| C61 | SECURITY supply invariant already allowed dust | SECURITY invariant 1 | matches Bootstrap burn | Consistent |
| C62 | Open PR #14 quality report sizes mix initcode and runtime | #14 only; not on `main` | `forge build --sizes` runtime matches README; #14 listed some initcode figures as runtime | Code-vs-doc finding F06 (owned by #14; not edited here) |
| C63 | Missed 30-minute settlement window is permanent | SECURITY, DEPLOYMENT, TOKENOMICS | expiry path sets `lastFinalizedEpoch` and emits `EpochExpired` | Consistent |

## Threat model and known-risks check

| Limitation | On `main` before this PR | Action |
|---|---|---|
| Spot-price push makes settlement fail closed | Documented in README, SECURITY, THREAT-MODEL, TOKENOMICS, DEPLOYMENT, ARCHITECTURE | Already consistent |
| Front-run between deploy tx 2 and tx 3 reverts `PoolTickMismatch` | Partial: 3-tx warning and generic pre-created pool; missing poisoned predicted TSEA / new-nonce recovery | Fixed in ARCHITECTURE, DEPLOYMENT, THREAT-MODEL, SECURITY, AUDIT-SCOPE |
| Founder key-loss / no-timelock | Documented | Left unchanged, including Safe sentences owned by #13 |
| Low Redeem dust-rounding F01 (#14) | Missing from SECURITY / THREAT-MODEL / TOKENOMICS | Documented as accepted Known Risk F01; founder-only; at most `9,195,256` wei per call; frozen code unchanged; flagged for the external auditor |
| Forced-BNB on FounderPool (#14) | Only generic stuck-donation wording | Added (F02) |
| `BurnEngineDeployer` missing event (#14) | Missing | Added as Informational (F03) |
| Post-deploy supply dust, including 888 wei from PR #11 | SECURITY/DEPLOYMENT mentioned dust; README/FAQ/TOKENOMICS said exact 1B | Fixed |
| `desiredOut == 0` no-op | Missing from TOKENOMICS settlement steps | Fixed |

## Fixes made in this PR

1. README, FAQ, TOKENOMICS, ARCHITECTURE, AUDIT-SCOPE: post-deploy supply is 1B minus Bootstrap dust; cite the 1e6 bound and the 888-wei PR #11 observation.
2. TOKENOMICS: BP1 example notes the unit test uses exact 1B with no dust burn.
3. TOKENOMICS: document `desiredOut == 0` no-op; document launch-strike zero-cost Redeem dust as accepted Known Risk F01.
4. DEPLOYMENT: oracle runbook first-chunk gas corrected to 11,692,840; 921 wei labeled as the mock fixture, 888 wei as the PR #11 observation.
5. DEPLOYMENT, ARCHITECTURE, THREAT-MODEL, SECURITY, AUDIT-SCOPE: tx2–tx3 pool front-run, `PoolTickMismatch`, poisoned predicted TSEA, new-nonce recovery.
6. SECURITY, THREAT-MODEL: accepted Known Risk F01 (Redeem zero-cost dust, founder-only, at most `9,195,256` wei per call, flagged for the external auditor), forced BNB, missing helper event.
7. THREAT-MODEL: Gate 0 rehearsal item notes PR #11 used placeholder accounts and does not close Gate 0.
8. README, SECURITY, AUDIT-SCOPE, DEPLOYMENT: aligned with main `a937e16` and kept no unpublished Slither log locations.
9. Added this file and linked it from ARCHITECTURE.

README edits are limited to the supply key-fact and the unpublished log-path clause. #12 also edits README build/review/layout/security sections and the same Slither bullet. #13 edits the README Safe sentence and documentation table. Signer sentences were not changed.

## Accepted Known Risk F01

Founder decision for PR #15: **F01 stays in the frozen code with no code change.** `FounderPool.exerciseRedeem` floors cost, so `amount <= 9,195,256` wei can be redeemed at `msg.value == 0` under the launch strike. The call is founder-only. Impact bound: at most `9,195,256` wei of TSEA per call. This is listed in `docs/SECURITY.md` and `docs/THREAT-MODEL.md` as an accepted Known Risk and is flagged for the external auditor to review.

## Code-vs-doc findings (later audit scope)

| ID | Severity | Finding | Why code was not changed |
|---|---|---|---|
| F01 | Low | `FounderPool.exerciseRedeem` floors cost, so `amount <= 9,195,256` wei can succeed at `msg.value == 0` under the launch strike | Founder-accepted Known Risk; frozen `src/` unchanged; flagged for the external auditor |
| F02 | Informational | Forced BNB on FounderPool cannot be rescued | By design: no admin/rescue |
| F03 | Informational | `BurnEngineDeployer.deployBurnEngine` sets `used = true` with no event | Frozen `src/` |
| F04 | Informational | `DeployLib` comment says a fork run observed 921 wei; 921 is the mock fixture; PR #11 observed 888 wei | Frozen `script/DeployLib.sol` |
| F05 | Informational | FounderPool unit tests use strike `1e12`, so they do not hit the launch-strike zero-cost path | Tests frozen for this docs PR |
| F06 | Informational | Open PR #14 lists some initcode sizes as runtime sizes | #14 owns `docs/quality/QUALITY-REPORT-2027-01.md`; this PR does not edit it |

No Critical or High documentation contradiction was found in the numeric protocol parameters. Independent audit is still required before deployment.

## Overlap with open PRs

- **#12:** README supply/log-path sentences. #12 also edits README, `docs/FAQ.md` contribute answer, root `SECURITY.md`, `CONTRIBUTING.md`, and CI. This PR does not redo those contributor/CI changes. FAQ edits here are the supply answers only.
- **#13:** README, FAQ, SECURITY, DEPLOYMENT, TOKENOMICS, ARCHITECTURE, THREAT-MODEL, AUDIT-SCOPE. This PR does not change signer wording. Shared-file edits are limited to supply, dust, settlement, threat-model, gas, and log-path sentences.
- **#14:** no shared files. F01–F03 are the same Low/Informational items #14 recorded; this PR only documents them in the existing known-risks pages.

Do not merge this PR from the agent request. Founder review only.
