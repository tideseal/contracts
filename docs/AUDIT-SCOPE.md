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
| `src/FounderPool.sol` | Redeem (paid, quota) and Commitment (vesting) buckets; BP1 |
| `src/FounderLock.sol` | Launch-anchored Redeem vesting and Commitment lock |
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

### FounderPool and FounderLock
- `T + K` invariant; `FounderPool` never spends tokens belonging to `FounderLock`.
- `sync()` is idempotent and permissionless; each of 120 months moves `K / (121 - month)`; after 120 months `commitmentUnvested == 0`.
- BP1: `x <= P`, split `xT = floor(x * T / P)`, `xK = x - xT` with the K cap; `TSEA.totalSupply()` check before and after the engine burn; pool balance never below `T + K`.
- Redeem: founder-only, fixed strike, monthly cap snapshot (`monthCap`, `monthCapMonth`, `exercisedInMonth`) cannot be bypassed by repeated exercises in the same month; cost round-up/rounding matches `amount * strike / 1e18`; `month == 120` blocks exercise and lets anyone burn the remainder.
- FounderLock: Redeem vesting `clamp((m - 12) / 60, 0, 1)` (fully vested at month 72); Commitment claimable only at `m >= 36`; only founder can claim; only FounderPool can notify; claims cannot exceed vested amounts; reentrancy safe.
- `FounderLock.claimCommitment()` syncs FounderPool first so a stale `K` does not block matured claims.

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
5. Can a malicious founder or leaked founder key extract more than the Redeem quota or claim Commitment before month 36?
6. Can `Bootstrap` be front-run, replayed, or left in a partially deployed state?
7. What happens if the pool has no liquidity, the oracle has fewer observations than the window needs, or the swap route runs out of TSEA?
8. Are there selector clashes or unsafe external calls in `Bootstrap` (NPM `mint`, low-level approvals, predicted address calls)?
9. Does a wrong external address (for example the SmartRouter instead of the SwapRouter) fail loudly, and where is it caught in deployment?
10. Can direct token donations, dust, or rounding be turned into profit or break accounting?

## Known changes to scrutinize

- `FounderPool.exerciseRedeem` added `monthCap`, `monthCapMonth` (sentinel `type(uint256).max`), and `exercisedInMonth` after a test found repeated exercises in one month could exceed the intended quota.
- `BurnEngine` holds back `maxSlippageBps` from the quote input (`effectiveIn`) so real PancakeSwap `exactOutputSingle` price impact does not demand more WBNB than `spend`. Unit mock tests alone did not catch this; the BSC fork integration test did.
- `Bootstrap` delegates `BurnEngine` deployment to `BurnEngineDeployer` because inlining it pushed runtime above 24,576 bytes. `BurnEngine`'s address is predicted from the helper's nonce 1.
- `increaseObservationCardinalityNext` was removed from `Bootstrap`: PancakeSwap v3 writes every slot upfront, so 16,000 slots cannot fit in one transaction. Oracle growth is a separate chunked runbook in `DEPLOYMENT.md`.
- `ISwapRouter` targets the SwapRouter at `0x1b81...`, not the SmartRouter at `0x13f4...`.
- Spec v1.4 changes to review: allocation 97% LP (970M) / 1% Redeem (10M) / 2% Commitment (20M); FDV $50k deployment example; E1 locks (Redeem cliff 12 + linear 60 months, Commitment claimable month 36); Bootstrap LP_AMOUNT/FOUNDER_POOL_AMOUNT constants; E2 founder pay and E4 Tide POL are off-chain policies (OpsVault Safe) with no core contract code.
- Parameter generator fixes before freeze: token1 ticks are ceil-aligned (`75150..160350` for the $50k/$250M example) so effective FDV rounds down in both token orientations; `strikePerTokenWei` is derived from the effective launch tick (`108,751,725,172` wei at BNB $458), not the raw target price. The Rust `tide_engine_quote` mirrors the v1.3 `effectiveIn` slippage headroom.
- `BurnEngine` constructor now rejects `startTime == 0`, `maxSlippageBps == 0`, and a code-less `pool` (in addition to the earlier checks).

## Test matrix and evidence

| Layer | Command | Current result |
|---|---|---|
| Unit + invariant tests | `forge test` | 52 unit test functions + 3 invariant suites (7 invariant functions) passing; fork tests skipped without env |
| Format | `forge fmt --check` | Clean |
| BSC fork tests | `RUN_FORK_TESTS=1 BSC_RPC_URL=<BSC RPC> forge test --match-path "test/fork/*" -vv` | 5 passing (Bootstrap, oracle growth, 3 integration) |
| Keeper dry-run | `tideseal-keeper --pool <pool> grow-oracle --target-cardinality 16000 --dry-run` | 500-slot chunk: 11,240,932 gas estimate; 32 chunks: 359,709,824 |
| Static analysis | Slither 0.11.6 | Complete at commit `a981508`: 65 results / 14 detector classes, no Critical/High; triaged in HQ audit folder. Aderyn retired upstream (binaries withdrawn 13 Nov 2026) and was not run |
| Invariants/fuzz | `test/invariant/*.t.sol` | FeeRouter + FounderPool/FounderLock + BurnEngine invariants (3 suites / 7 invariant functions): each invariant function executes 64 runs of 64 calls (4,096 calls total, 0 reverts). Partial: Bootstrap has unit/fork tests, no stateful handler yet |
| Spec-to-code review | Internal read-only review | PASS WITH NOTES; Medium/Low gaps fixed or tracked before freeze |
| Independent review | External or grant-funded human review | Pending (Gate 0) |

Fork evidence from the latest runs:
- `Bootstrap.fork.t.sol`: deploy gas 9,751,094; token, FounderPool, FeeVault owner, pool tick, LP liquidity, and zero-fee collect verified.
- `OracleGrowth.fork.t.sol`: 1 → 501 → 502 chunks; first 500-slot chunk 11,155,617 gas; second 1-slot chunk 56,349 gas; first swap bumps actual cardinality to 502; 1-hour `observe` succeeds after a second swap.
- `Integration.fork.t.sol`: fee flow from a 140 WBNB swap (0.238 WBNB LP fees at the 68% LP share), routed 90/5/3/2; month-1 / epoch-5 settlement on a real Pool and SwapRouter; BP1 split and FounderLock tranche verified; below-minSpend retry and circuit-breaker skip verified.

## Audit deliverables and Gate 0 exit criteria

The review should produce a written report over the frozen commit with severity labels (Critical / High / Medium / Low / Informational) and a fix review for non-informational findings. Gate 0 closes only when:

- No Critical or High finding remains open.
- Every Medium/Low finding has a fix or a written, dated acceptance rationale.
- The final commit hash is recorded in `docs/DEPLOYMENT.md` and on the TIDESEAL Roadmap.
- The deployment commit equals the audited commit (no post-audit edits without re-review).
- Audit funding/LOI, ownership map, FeeVault verification, deployment simulation, and the three Safe signer addresses are published.
