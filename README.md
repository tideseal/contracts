<p align="center">
  <img src="docs/assets/banner.png" alt="TIDESEAL — $TSEA on BNB Chain" width="100%">
</p>

# TIDESEAL Contracts ($TSEA)

<p>
  <a href="https://github.com/tideseal/contracts/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/tideseal/contracts/ci.yml?branch=main&label=CI"></a>
  <img alt="status" src="https://img.shields.io/badge/status-pre--launch%20%C2%B7%20Gate%200-orange">
  <img alt="audit" src="https://img.shields.io/badge/independent%20audit-not%20yet%20done-red">
</p>

> **Status: Gate 0 — pre-launch, pre-audit, not deployed. No TSEA token exists on mainnet yet.**
> Nothing in this repository is an offer, a solicitation, or financial advice. Do not send funds to any address claiming to be TIDESEAL before the official deployment record is published here.

Smart contracts for **TIDESEAL ($TSEA)** on BNB Smart Chain (BEP-20): a fixed-supply token with a collect-only LP fee vault, an immutable fee router, a deterministic TWAP buyback-and-burn engine, and a time-locked founder alignment pool.

## Contracts

| File | Role |
|---|---|
| `src/TSEA.sol` | BEP-20 token, fixed 1,000,000,000 supply, own `burn(uint256)`, no owner/mint/tax/blacklist/pause/proxy |
| `src/FeeVault.sol` | Holds the PancakeSwap v3 LP NFT (`tokenId` immutable); `collect()` only forwards fees to `FeeRouter` |
| `src/FeeRouter.sol` | TSEA-side fees burned 100%; WBNB-side split 90% BurnEngine / 5% Ops / 3% Bounty / 2% Community |
| `src/BurnEngine.sol` | Tide Engine v1: 7-day epochs, WBNB reservoir, 60-min TWAP at the boundary, circuit breaker, `exactOutputSingle`, hard caps, burn |
| `src/FounderPool.sol` | 4% founder alignment pool: 0.5% Redeem (5,000,000 TSEA; founder-only, fixed strike, months 13..60 with cumulative carry-forward eligibility, expiry burn from month 61) + 3.5% Commitment (35,000,000 TSEA; 36-month cliff, 60 monthly tranches at months 37..96); BP1 pro-rata burn |
| `src/FounderLock.sol` | Vesting ledger: Redeem per-exercise tranches (cliff 12 + linear 48 months from each exercise month, max horizon month 120; same-month exercises merge, max 48 tranches) and Commitment (claimable from month 37) |
| `src/Bootstrap.sol` | One-shot deployer (CREATE, no admin): deploys core contracts, initializes the pool, mints the LP position to the predicted FeeVault address |
| `src/BurnEngineDeployer.sol` | One-shot helper tied to the Bootstrap controller; keeps Bootstrap runtime below the 24,576-byte EIP-170 limit |
| `src/libraries/TickMath.sol` | Port of Uniswap v3-core TickMath (GPL-2.0-or-later) |
| `src/interfaces/` | Local interfaces for TSEA/FeeRouter/FounderPool/FounderLock and PancakeSwap v3 |
| `script/Deploy.s.sol` + `script/DeployLib.sol` | Deterministic Foundry deploy script + pure config/validator/verification library (deep-audit L-03): pinned BSC addresses, 23-field `DeployConfig` built from constants, pre-broadcast factory/address guards, post-deploy verification and deployment record |

## Key facts

- Supply: fixed 1,000,000,000 TSEA, allocated 96% single-sided LP (960M), 0.5% Redeem (5M), and 3.5% Commitment (35M). There is no presale or public sale. Founder pool = 4% (40M TSEA), founder-approved with the S5-flex schedule on 31 December 2026; founder tokens are ordinary TSEA with no voting rights or special class.
- Pool: PancakeSwap v3 TSEA/WBNB, fee tier 0.25% (2500), tick spacing 50.
- SwapRouter: `0x1b81D678ffb9C0263b24A97847620C99d213eB14` (8-field structs with `deadline`). **Not** the SmartRouter `0x13f4EA83D0bd40E75C8222255bc855a974568Dd4`, whose selectors differ.
- Initial FDV target: **$50,000** at BNB $458 (target price $0.00005 per TSEA), tick-rounded down (≤ 0.5%) for both token orientations. Example effective FDV: **$49,808.29**, with strike **`108,751,725,172`** wei per TSEA (about $0.0000498 per TSEA at BNB $458). Active LP range upper FDV target: **$10,000,000,000** (founder-approved 1 Jan 2027; effective **$9,994,754,659.87** at BNB $458, token0 ticks -160350..-38250 / token1 ticks 38250..160350, upper strike `21,822,608,427,667,810` wei per TSEA; max WBNB at the range top ~46,767 WBNB ≈ $21.42M; launch depth nearly unchanged). The earlier example used a $250,000,000 upper target (effective $249,635,084.13 at token0 tick -75150 / token1 tick 75150).
- Fee flow: TSEA side 100% burn; WBNB side 90% BurnEngine / 5% OpsVault / 3% BountyVault / 2% CommunityVault. Pancake v3's 68% LP share gives about 0.17% effective LP fee on the 0.25% tier.
- Deployment: use `script/Deploy.s.sol` (see [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md)); the 23-field config is built from `script/DeployLib.sol` constants, the Factory is checked before broadcast, and the broadcast is three sequential transactions, so use a private/MEV-protected RPC or atomic orchestration. The active upper range is the founder-approved ~$10B FDV target (spec v1.5; `TOKEN0_TICK_UPPER = -38250` in `script/DeployLib.sol`) and can be adjusted with that single constant edit if changed again.
- Founder schedule (S5-flex): Redeem 5,000,000 is exercisable only by the founder in full months 13..60, capped by cumulative eligibility `floor(5,000,000 × (m - 12) / 48)` for months 13..59 and the full 5,000,000 from month 60; unused allowance carries forward (no mandatory monthly batch). At the example strike, the full 5,000,000 costs **0.54375862586 BNB**. Unexercised Redeem can be burned by anyone from month 61 (`NotExpired` through month 60). Each exercise vests separately in `FounderLock`: cliff 12 months, then linear over 48 months (exercise at m13: first unlock m26, full m73; exercise at m60: first unlock m73, full m120). Commitment 35,000,000 has a 36-month cliff, then 60 monthly tranches at months 37..96 (first tranche m37 = 583,333.333333333333333333; full at m96; claimable from m37).
- The core contracts have no admin, upgrade path, or proxy. Three separate Safe vaults receive the 10% non-burn WBNB share and are published before deployment. Planned Safe design: each Safe has 3 to 5 owners (founder plus 2 to 4 independent signers), threshold at least 2 (higher allowed), **Founder Guard founder-required** on every tx incl. owner changes (pending PR #10); Safe 1.5.0 SafeL2, official CompatibilityFallbackHandler, delegatecall only to MultiSendCallOnly, one shared Guard; no recovery timelock (founder key loss is a Known Risk: vaults freeze); Guard must be reviewed before Safe creation.

## Documentation

| Document | What is inside |
|---|---|
| [`docs/TOKENOMICS.md`](docs/TOKENOMICS.md) | Allocation, pool and price, fee flow, Tide Engine rules, FounderPool/FounderLock, BP1 worked example |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | System diagram, contract map, deployment sequence, fee flow, BurnEngine state machine, S5-flex summary, trust boundaries |
| [`docs/SECURITY.md`](docs/SECURITY.md) | Permissions table, invariants, external assumptions, known limitations, validation status |
| [`docs/THREAT-MODEL.md`](docs/THREAT-MODEL.md) | Assets/actors, invariants, threat scenarios and mitigations, accepted residual, out-of-scope, open Gate 0 items |
| [`docs/AUDIT-SCOPE.md`](docs/AUDIT-SCOPE.md) | In/out of scope, invariants, fork evidence, Gate 0 exit criteria |
| [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) | Frozen parameters, deterministic Bootstrap deploy script, chunked oracle runbook, keeper operation, post-deploy verification |
| [`docs/DEPLOY-REHEARSAL.md`](docs/DEPLOY-REHEARSAL.md) | Local-fork broadcast rehearsal of the frozen deploy script, failure/recovery cases, and chain-97 simulation notes |
| [`docs/FAQ.md`](docs/FAQ.md) | Plain-language answers on audit/deploy status, tokenomics, fees, founder schedule, BP1, governance, Safe design, contribution |
| [`docs/multisig/`](docs/multisig/README.md) | Safe signer model, SEAL gap analysis, onboarding, tx verification, inventory, emergency procedures |

## Build and test

Built with Foundry (v1.11.0), solc 0.8.30, OpenZeppelin Contracts 5.7.0, optimizer 200, `via_ir = true`, EVM `cancun`. The repository ships a devcontainer so builds and fork tests can run in GitHub Codespaces.

```bash
forge build
forge test
forge fmt --check
forge coverage --keep-optimizer --skip "test/fork/**" --report summary

# BSC fork tests (real PancakeSwap v3 pool, NPM, SwapRouter)
# They are skipped automatically unless RUN_FORK_TESTS is set.
# Any archive-capable BSC RPC works; bsc-rpc.publicnode.com returned Cloudflare 403 on 31 Dec 2026.
RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org \
  forge test --match-path "test/fork/*" -vv
```

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for setup, style, and pull request rules.

## How to review

Independent reviewers should start with [issue #9](https://github.com/tideseal/contracts/issues/9). The frozen candidate is commit [`fe5f56d`](https://github.com/tideseal/contracts/commit/fe5f56d). Scope is listed in [`docs/AUDIT-SCOPE.md`](docs/AUDIT-SCOPE.md).

```bash
git checkout fe5f56d
forge test
```

Report exploitable or sensitive bugs through private vulnerability reporting (**Security → Report a vulnerability**) as described in [`SECURITY.md`](SECURITY.md). Non-sensitive findings can use the review-finding issue template and should name the commit you reviewed. This project is not independently audited, not deployed, and has no token or presale.

Current results (1 January 2027 local run on the L-03 deploy-script + founder decisions 1A/2A commit, S5-flex + 4% founder pool; supersedes the `4d93f37`/`a981508` test counts):

- 150 unit test functions passing: TSEA 9, FeeVault 14, FeeRouter 9, FounderPool/FounderLock 44 (40 in `FounderPoolTest` + 4 in `FounderLockTrancheTest`), BurnEngine 18, Bootstrap 11, BurnEngineOrientation 4, DeploymentParams 3, Reentrancy 9, QuoteMath 2, BurnEngineBounds 5, DeployScript/DryRun 22 (20 in `DeployScriptTest` including 1 fuzz + 2 in `DeployDryRunTest`). This includes 4 fuzz tests (512 runs each), 9 explicit reentrancy tests (`Reentrancy.t.sol`), 3 junk-NFT/recipient-squat tests, both-orientation tick/strike/FDV and BurnEngine tests, exact `effectiveIn`/`amountInMax`/`OutputMismatch`/`SpentTooMuch` and epoch-boundary tests, Bootstrap one-shot/atomicity tests, and the S5-flex BP1 exact example in Solidity. Deploy-script coverage: pinned canonical BSC addresses (SmartRouter rejected), both orientation ranges/boundary/tick spacing, exact launch sqrtPriceX96, TickMath-derived strike (`108,751,725,172` wei/TSEA) and effective FDVs, predicted CREATE addresses (incl. nonces 0/127/128/1000), 23-field config construction, invalid-config rejection, and a local mock dry-run of precheck → deploy → `verifyDeployment`. Founder schedule coverage: cumulative Redeem eligibility and carry-forward (m24/m36/m60), over-eligibility and window reverts (m<=12 `OverQuota`, m>=61 `WindowClosed`), expiry (`NotExpired` at m60, burn at m61, Commitment untouched), per-tranche Redeem boundaries (m13 and m60 exercises, same-month merge, 48-tranche cap, multi-month sums, no over-release), and the Commitment cliff/tranche/clip schedule (zero through m36, first tranche m37, full m96, idempotent sync, claim from m37, no double claim).
- 4 stateful invariant suites (11 invariant functions) passing: FeeRouter conservation; FounderPool solvency, FounderLock accounting (including `redeemReleased <= redeemEntitlement`, tranche cap, zero Commitment before cliff), and supply/vesting monotonicity (including `lastVestMonth` bounded to 36..96 and `redeemRemaining + redeemExercised <= 5M`); BurnEngine supply burn-only with no leftover TSEA in the engine, WBNB conservation between engine and router, and epoch-finality monotonicity; Bootstrap one-shot outcomes, deploy-state/atomicity consistency, post-deploy params/balances (40M FounderPool, 960M LP), and absence of admin selectors. The FounderPool handler adds forward month jumps so expiry (`m >= 61`) and full Commitment vesting (`m >= 96`) are exercised. Each invariant function executes 64 runs of 64 calls (4,096 calls total, 0 reverts).
- `forge test` without fork env: **154 passed, 0 failed, 5 skipped** (159 total). `forge fmt --check` is clean; `forge build --sizes` keeps every contract under EIP-170 with unchanged runtime sizes (no `src/` logic change; only a comment-only `FounderPool` NatSpec edit: Bootstrap 20,258; BurnEngine 7,716; BurnEngineDeployer 9,913; FeeRouter 1,919; FeeVault 1,125; FounderLock 2,848; FounderPool 4,068; TSEA 1,744 bytes). GitHub Actions `CI` run `53018671152` on `eafd1d2`: **success** (fmt, `forge build --sizes`, `forge test`). BSC fork suite rerun at `eafd1d2` in Codespace (`BSC_RPC_URL=https://bsc-dataseed.binance.org`; publicnode returned Cloudflare 403): **5 passed, 0 failed** — Bootstrap (deploy gas 17,017,648), OracleGrowth (chunks 1→501→502; first 500-slot chunk 11,692,840 gas), 3 integration tests (fee flow → month-37/epoch-159 settlement → BP1 → month-96 vest/claim; below-minSpend retry; circuit-breaker skip), all using the active $10B upper range.
- Off-chain math, keeper, and report generator live in `tideseal/tools` `531fed9` (CI `53018112802` green: 17 core + 11 CLI + 15 keeper + 2 report = 45 tests); keeper mirrors TWAP clamp, quote high-ratio parity, and the active $10B range examples; `tideseal-core` TickMath port is GPL-2.0-or-later (D-09).
- Slither 0.11.6 rerun at `eafd1d2`: **74 results / 17 detector classes** (4 High-impact/Medium-confidence, 3 Medium-impact/High-confidence, 20 Medium/Medium, 29 Low/Medium, 16 Informational/High, 2 Informational/Medium); all 7 High/Medium-impact items are triaged known false positives/design checks (weak-prng on `_meanTick` floor modulo; 3 reentrancy-balance on lock-guarded `BurnEngine.settleEpoch`; incorrect-equality on intentional FounderLock same-month merge, `desiredOut == 0`, and `liquidity == 0`). No unfixed Critical/High. Independent human audit is still pending (Gate 0). CI now reruns Slither and uploads SARIF; known findings are baselined so they do not fail the job. Aderyn is retired upstream; CI builds the last source tag and uploads a report.

> Mainnet keys never go into Codespaces. Deployment happens only after independent audit (Gate 0), from a hardware wallet, with the audited commit recorded in `docs/DEPLOYMENT.md`.

## Repository layout

```text
src/                 contracts, interfaces, TickMath
script/              deterministic Bootstrap deploy script + config/validator/verification library (L-03)
test/                unit, invariant, and BSC fork tests (test/fork/*.fork.t.sol)
docs/                TOKENOMICS, SECURITY, AUDIT-SCOPE, DEPLOYMENT
.devcontainer/       Codespaces definition (Foundry 1.11.0 + Node 22)
.github/workflows/   CI (fmt, build, tests, coverage, gas, Slither, Aderyn)
CONTRIBUTING.md      setup, frozen-scope rule, and pull request checklist
SECURITY.md          private vulnerability reporting
```

## Security

- Not audited yet. Do not call TSEA, these contracts, or this repository "audited" until an independent report over the deployed commit is published.
- Known limitation (founder-accepted residual Medium, 1 Jan 2027): a spot-price push beyond the settlement slippage tolerance makes the epoch fail closed (swap reverts, no buy, reservoir kept; no partial fill or fallback). It is documented for independent auditor review in [`docs/SECURITY.md`](docs/SECURITY.md) and is not fixed or a security guarantee.
- No private keys, seeds, or `.env` files in this repository.
- See [`SECURITY.md`](SECURITY.md) and [`docs/SECURITY.md`](docs/SECURITY.md) for private disclosure guidance and known limitations.
- Contribution workflow: [`CONTRIBUTING.md`](CONTRIBUTING.md).

## License

MIT for project files; see `LICENSE`. `src/libraries/TickMath.sol` is ported from Uniswap v3-core and is licensed **GPL-2.0-or-later** (see its SPDX header). The Rust constants in `tideseal/tools` that are derived from TickMath keep the same origin note.
