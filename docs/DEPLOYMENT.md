# Deployment Runbook

> Status: pre-audit, not deployed. Do not run the mainnet steps until Gate 0 closes. Mainnet keys never go into Codespaces, this repository, or chat.

## Gate 0 prerequisites

All of these must be true before a mainnet transaction is sent:

- [ ] Independent human review or audit over the frozen commit with no open Critical or High findings.
- [ ] Audit funding or a letter of intent secured, and the audit report or status linked from the org README.
- [ ] Final parameters frozen and the audit commit recorded here; the deployment commit equals the audited commit.
- [ ] FeeVault ownership verification, full ownership map, and a fork/testnet deployment simulation completed.
- [ ] Three separate 2-of-3 Safe multisigs (OpsVault, BountyVault, CommunityVault), each with the founder plus two independent signers, addresses published before deployment.
- [ ] Founder-approved allocation and S5-flex schedule published: 4% founder pool = 0.5% Redeem (5,000,000 TSEA) + 3.5% Commitment (35,000,000 TSEA), LP 960,000,000 TSEA (96%), total 1,000,000,000; no voting rights or special class. Redeem: founder-only, fixed strike, months 13..60 with cumulative carry-forward eligibility (0 for m<=12, floor(5,000,000e18*(m-12)/48) for 13..59, full at m>=60), unexercised Redeem burnable by anyone from month 61, per-exercise vesting in FounderLock (cliff 12 + linear 48 months; max horizon month 120). Commitment: 36-month cliff, 60 monthly tranches at months 37..96, claimable from month 37.
- [ ] Off-chain policies published: E2 (founder/contributor pay from OpsVault ≤40%, invoice + co-signer, WBNB/stable not TSEA; no contract code), E4 (Tide POL via OpsVault starting once OpsVault has ≥0.05 WBNB or at Gate 1, up to 20% of monthly WBNB inflow: half buys TSEA, then that TSEA and the other half are paired into a wide-range TSEA/WBNB LP position held by the OpsVault Safe, monthly disclosure).
- [ ] Deployer action executed from a hardware wallet on a clean machine, not from Codespaces or this repository.
- [ ] Oracle growth plan and keeper funded with a small, low-balance hot key (never a Safe signer or the deployer key).

If any prerequisite is missing, stop. There is no admin or rescue function after deployment.

## Chain and contract addresses

| Item | Value |
|---|---|
| Network | BNB Smart Chain mainnet, chain ID 56 |
| WBNB | `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c` |
| PancakeSwap v3 Factory | `0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865` |
| NonfungiblePositionManager | `0x46A15B0b27311cedF172AB29E4f4766fbE7F4364` |
| **SwapRouter used by BurnEngine** | **`0x1b81D678ffb9C0263b24A97847620C99d213eB14`** |
| SmartRouter (incompatible, do not use) | `0x13f4EA83D0bd40E75C8222255bc855a974568Dd4` |
| Pool fee / tick spacing | `2500` (0.25%) / `50` |
| Source of public RPC and fork tests | any archive-capable BSC RPC; do not hardcode keys |

Verify the SwapRouter on-chain before deployment:

```bash
cast call 0x1b81D678ffb9C0263b24A97847620C99d213eB14 "WETH9()(address)" --rpc-url $BSC_RPC_URL
# expected: 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c
cast call 0x1b81D678ffb9C0263b24A97847620C99d213eB14 "factory()(address)" --rpc-url $BSC_RPC_URL
# expected: 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865
cast code 0x1b81D678ffb9C0263b24A97847620C99d213eB14 --rpc-url $BSC_RPC_URL | grep -o "63db3e2198" | head -1
# expected selector present: exactOutputSingle with deadline
```

The SmartRouter at `0x13f4EA...` uses 7-field single-hop structs without `deadline` and has a different selector. Using it as `swapRouter` would make `BurnEngine.settleEpoch()` revert at the swap.

## Parameters to freeze

Use the Rust tools to generate the tick parameters from the final BNB/USD snapshot and FDV targets, then check the output by hand before encoding the deployment transaction:

```bash
cargo run -p tideseal-cli -- bootstrap-config \
  --fdv-start-usd 50000 --fdv-end-usd 250000000 \
  --bnb-usd 458 --token-position token0
```

Spec v1.4 deployment example (TSEA = token0, BNB $458 snapshot):

| Field | Value |
|---|---|
| Initial FDV target | $50,000 (both orientations tick-rounded **down**, ≤ 0.5% below target) |
| Effective launch FDV | $49,808.29 |
| Effective range upper FDV | $249,635,084.13 (target $250,000,000) |
| Price target | $0.00005 per TSEA |
| `tickLower` / `tickUpper` | `-160350` / `-75150` |
| `expectedTick` | `-160350` |
| `sqrtPriceX96` | `26127488260606905400530315` |
| `strikePerTokenWei` | `108,751,725,172` wei per whole TSEA (from effective launch tick) |
| Allocation (S5-flex, 4% founder pool) | 960,000,000 LP (96%) / 5,000,000 Redeem (0.5%) / 35,000,000 Commitment (3.5%) |
| Full Redeem cost at this strike | `5,000,000e18 * 108,751,725,172 / 1e18 = 543,758,625,860,000,000` wei = **0.54375862586 BNB** |

For TSEA = token1 the same inputs produce `tickLower = 75150`, `tickUpper = 160350`, `expectedTick = 160350`, `sqrtPriceX96 = 240248954387660391812425877369667`; strike and effective FDVs are identical. Token1 ticks are ceil-aligned so FDV still rounds down. Whether TSEA is token0 or token1 depends on the Bootstrap CREATE address versus WBNB; simulate the deployment to learn the predicted address first, then generate the config for that ordering. Never derive the strike from the raw target price if the tool reports an effective FDV below target, and regenerate both ticks and strike with the final BNB/USD snapshot at deploy time.

BurnEngine parameters:

| Field | Value |
|---|---:|
| `epochDuration` | 604800 (7 days) |
| `twapWindow` | 3600 |
| `maxSettleDelay` | 1800 |
| `minSpend` | 50000000000000000 (0.05 WBNB) |
| `spendBps` | 2500 |
| `maxSpendPerEpoch` | 2000000000000000000 (2 WBNB) |
| `maxBuyPerEpoch` | 5000000000000000000000000 (5,000,000 TSEA) |
| `maxSlippageBps` | 150 |
| `maxTwapRiseTicks` | 487 |
| `deadlineWindow` | 300 |

## One-shot Bootstrap sequence

`Bootstrap` deploys everything with CREATE from its own nonce sequence. `BurnEngine` is deployed by `BurnEngineDeployer` (first CREATE from the helper, nonce 1) so the Bootstrap runtime stays under 24,576 bytes.

1. Deploy `Bootstrap` from the deployer (hardware wallet). Record its address.
2. Deploy `BurnEngineDeployer` with constructor argument `controller = Bootstrap address`.
3. Predict the CREATE addresses:
   - `TSEA` = CREATE(Bootstrap, nonce 1)
   - `FeeRouter` = nonce 2
   - `FounderPool` = nonce 3
   - `FounderLock` = nonce 4
   - `BurnEngine` = CREATE(BurnEngineDeployer, nonce 1)
   - `FeeVault` = CREATE(Bootstrap, nonce 5)
   - Pool address = `Factory.getPool(TSEA, WBNB, 2500)` after pool creation; the pool is created inside `deploy`.
4. Encode `Bootstrap.DeployConfig` with the frozen config: `wbnb`, `npm`, `swapRouter` (`0x1b81...`), `burnEngineDeployer`, `opsVault`, `bountyVault`, `communityVault`, `founder`, `strikePerTokenWei`, `sqrtPriceX96`, `expectedTick`, `tickLower`, `tickUpper`, and all BurnEngine parameters. Double-check token ordering for ticks.
5. Call `Bootstrap.deploy(cfg)` once. Inside that transaction:
   - `TSEA` is deployed and the full 1,000,000,000 TSEA supply is minted to Bootstrap.
   - `FeeRouter`, `FounderPool`, `FounderLock` are deployed at the predicted addresses.
   - The TSEA/WBNB pool is created and initialized at `sqrtPriceX96`; the current tick must equal `expectedTick`.
   - `BurnEngine` is deployed through `BurnEngineDeployer` and must land at the predicted address.
   - `NPM.mint` mints the 960,000,000 TSEA single-sided LP NFT directly to the predicted `FeeVault` address with the configured range. Bootstrap records the returned `tokenId`; the caller does **not** receive the NFT.
   - `FeeVault` is deployed with the immutable `tokenId`; its constructor verifies `ownerOf(tokenId) == FeeVault`, pair, and fee tier.
   - 40,000,000 TSEA is sent to `FounderPool` (5,000,000 Redeem + 35,000,000 Commitment).
   - Any TSEA dust left in Bootstrap (from single-sided mint rounding) is burned.
   - `TidesealDeployed` is emitted. Bootstrap and `BurnEngineDeployer` are single-use afterward.
6. Observation cardinality is **not** set inside Bootstrap. Grow it with the keeper right after deployment (next section).

Do not add owner/rescue functions or edit contracts after deployment. If a parameter or address is wrong before sending, stop and fix the config.

## Oracle cardinality runbook

PancakeSwap v3's `increaseObservationCardinalityNext` writes every new observation slot upfront (`observations[i].blockTimestamp = 1`), which costs roughly 22,000 gas per slot. A single call for 16,000 slots needs roughly 360M gas and cannot fit in a BNB Chain transaction. Grow it in chunks instead.

Target and measurements on a real BSC fork / public RPC:

| Item | Value |
|---|---:|
| Target `observationCardinalityNext` | 16,000 |
| Chunk size | 500 slots |
| Number of chunks | 32 |
| Gas for first 500-slot chunk (fork test) | 11,155,617 |
| Keeper dry-run gas estimate for 500 slots | 11,240,932 |
| Total gas estimate for 32 chunks | 359,709,824 |
| BSC per-transaction safety cap in keeper | 20,000,000 gas (`--max-gas`) |

Runbook:

1. Immediately after mainnet deployment, simulate the growth plan on the real pool (read-only, no key):

```bash
cargo run -p tideseal-keeper -- \
  --rpc-url $BSC_RPC_URL --pool <POOL_ADDRESS> \
  grow-oracle --target-cardinality 16000 --chunk 500 --max-gas 20000000 --dry-run
```

2. Send chunks with a low-balance keeper key exported only in the environment:

```bash
export TIDESEAL_KEEPER_KEY=0x...   # hot key with a small BNB balance, not a Safe signer
cargo run -p tideseal-keeper -- \
  --rpc-url $BSC_RPC_URL --pool <POOL_ADDRESS> \
  grow-oracle --target-cardinality 16000 --chunk 500 --max-gas 20000000 --max-chunks 64
```

The keeper calls `eth_estimateGas` for each chunk, halves the chunk until the buffered gas limit fits `--max-gas`, sends with a 20% gas buffer and 1.2× gas price, waits for receipts, and logs one JSON line per chunk. It stops when `observationCardinalityNext >= 16,000` or after `--max-chunks`.

3. Verify after growth:

```bash
cast call <POOL_ADDRESS> "slot0()(uint160,int24,uint16,uint16,uint16,uint32,bool)" --rpc-url $BSC_RPC_URL
# the 5th return value (observationCardinalityNext) must be 16000
```

4. Notes:
   - Actual `observationCardinality` stays 1 until the first swap or in-range liquidity change writes an observation; that first write bumps it to the grown `observationCardinalityNext` (16,000) and starts filling the ring.
   - Until enough observations exist, `pool.observe([3600, 0])` reverts `OLD`; `BurnEngine.settleEpoch()` fails closed and can be retried within the 30-minute window.
   - Do not call `increaseObservationCardinalityNext(16000)` in one transaction and do not put it back into Bootstrap.
   - A 1-slot chunk costs about 56,349 gas (second chunk in the fork test); a 500-slot chunk is the standard unit.

## Keeper operation

Read-only checks first (no key):

```bash
# Tide Report JSON: epoch phase, window, TWAP, quote, oracle status
cargo run -p tideseal-keeper -- --rpc-url $BSC_RPC_URL --engine <BURN_ENGINE> status

# Simulate settlement without sending
cargo run -p tideseal-keeper -- --rpc-url $BSC_RPC_URL --engine <BURN_ENGINE> settle --dry-run

# Continuous loop: status, settle in window, one oracle chunk per cycle if below target
cargo run -p tideseal-keeper -- --rpc-url $BSC_RPC_URL --engine <BURN_ENGINE> \
  run --target-cardinality 16000 --chunk 500 --poll-seconds 10
```

Rules:
- The keeper key is read only from `TIDESEAL_KEEPER_KEY`. It needs a small BNB balance for gas. It has no privileges; leaking it only risks that key's gas balance.
- `settleEpoch()` is sent only when the phase is `window_open`, `planned_spend >= minSpend`, and the TWAP check in the status report succeeds (`oracle_ready`). The keeper simulates the call first and reports `simulation_failed` instead of sending a reverting transaction.
- Settlement is valid only inside `[boundary, boundary + 1800s]`. Missing the window is permanent for that epoch; the reservoir stays in the engine for later epochs.
- The circuit breaker skip is a terminal outcome and should be sent (it updates the baseline); do not try to "fix" a skip.
- A public RPC may rate-limit `eth_call`/`eth_estimateGas`. Use a paid or archive endpoint for production keeper runs; the fork tests use `https://bsc-rpc.publicnode.com` only for development.

## Post-deployment verification checklist

Publish the full list of addresses, transaction hashes, and predicted-vs-actual checks. At minimum verify:

- [ ] `TSEA.totalSupply()` equals 1,000,000,000 TSEA minus at most a few wei of dust burned by Bootstrap (fork test bound `< 1e6` wei; previous run observed 921 wei dust).
- [ ] `TSEA.balanceOf(FounderPool)` == 40,000,000 TSEA; `redeemRemaining` == 5,000,000; `redeemExercised` == 0; `commitmentUnvested` == 35,000,000; `lastVestMonth()` == 36; `month()` == 0. `Bootstrap.LP_AMOUNT()` == 960,000,000e18; `Bootstrap.FOUNDER_POOL_AMOUNT()` == 40,000,000e18; `FounderPool.INITIAL_REDEEM()` == 5,000,000e18; `INITIAL_COMMITMENT()` == 35,000,000e18; `REDEEM_EXERCISE_END()` == 60; `COMMITMENT_CLIFF_MONTHS()` == 36; `COMMITMENT_VEST_END()` == 96. `FounderLock.CLIFF_MONTHS()` == 12, `VEST_MONTHS()` == 48, `COMMITMENT_CLIFF_MONTHS()` == 36, `MAX_REDEEM_TRANCHES()` == 48, `redeemTrancheCount()` == 0.
- [ ] `TSEA.balanceOf(address(npm.pool()))` / LP position liquidity corresponds to 960,000,000 TSEA minus at most a few wei of single-sided mint dust.
- [ ] `FeeVault.tokenId()` equals the minted token ID; `NPM.ownerOf(tokenId)` == `FeeVault`.
- [ ] `FeeVault` is the LP position owner and `NPM.positions(tokenId)` reports the expected TSEA/WBNB pair, fee 2500, tickLower, tickUpper, and liquidity > 0.
- [ ] Pool `slot0`: `sqrtPriceX96` equals config, current tick equals `expectedTick`, `observationCardinalityNext` >= 1 before growth and 16,000 after the runbook.
- [ ] `BurnEngine` immutable parameters match the frozen table; `lastFinalizedEpoch == 0`, `lastTwapSet == false`.
- [ ] `FeeRouter` immutables point to TSEA, WBNB, BurnEngine, OpsVault, BountyVault, CommunityVault.
- [ ] `FounderLock` immutables point to TSEA, founder, FounderPool, launchTime.
- [ ] `Bootstrap` and `BurnEngineDeployer` used flags are true; no one can deploy again.
- [ ] Call `FeeVault.collect()` once (permissionless, zero fees is a no-op) and confirm it does not revert.
- [ ] Ownership map published: every contract has no owner; three Safes' signers and thresholds published; no deployer key holds any contract role.

## Fork test evidence

Run before deployment (Codespaces or local with Foundry v1.11.0):

```bash
forge test
# Any archive-capable BSC RPC works; bsc-rpc.publicnode.com returned Cloudflare 403 on 31 Dec 2026.
RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org forge test --match-path "test/fork/*" -vv
```

Latest results on 31 December 2026 at commit `15caea0` (S5-flex + 4% founder pool; supersedes `4d93f37`):

- Unit + invariants: **122 unit test functions + 4 invariant suites (11 invariant functions)** passing without fork env (TSEA 9, FeeVault 14, FeeRouter 9, FounderPool/FounderLock 44, BurnEngine 18, Bootstrap 11, BurnEngineOrientation 3, DeploymentParams 3, Reentrancy 9, QuoteMath 2). `forge test` reports **126 passed, 0 failed, 5 skipped (131 total)**. GitHub Actions `CI` run `52989188236` on `15caea0`: success (fmt, build --sizes, test). `forge fmt --check` is clean. `forge build --sizes` shows every contract under EIP-170 (Bootstrap 20,258; BurnEngine 7,716; BurnEngineDeployer 9,913; FeeRouter 1,919; FeeVault 1,125; FeeVaultDeployer 602; FounderLock 2,848; FounderPool 4,068; TSEA 1,744 bytes runtime). Invariants cover FeeRouter conservation; FounderPool/FounderLock solvency/accounting (S5-flex tranche cap, entitlement bound, Commitment cliff, `lastVestMonth` in [36, 96], redeem buckets ≤ 5M); BurnEngine supply/WBNB/epoch-finality; and Bootstrap one-shot/atomicity/params/no-admin with the 40M FounderPool / 960M LP split. Each invariant function executes 64 runs × 64 calls (4,096 calls, 0 reverts).
- S5-flex founder tests: `test/FounderPool.t.sol` has 44 tests covering cumulative carry-forward eligibility, `OverQuota`/`WindowClosed`/`NotExpired`, expiry at m61 with Commitment untouched, per-tranche vesting boundaries (m13/m24/m60), same-month merge and 48-tranche cap, Commitment month-by-month sync 37..96, claims from m37, no double claim, and BP1 at m37/m60/m96/after-expiry/empty-pool plus the exact month-37 BP1 example for T = 5,000,000 and K = 35,000,000.
- BSC fork tests: **5 passed, 0 failed, 0 skipped at `15caea0`** in Codespace (`RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org forge test --match-path "test/fork/*" -vv`; `bsc-rpc.publicnode.com` returned Cloudflare HTTP 403 at run time).
  - `Bootstrap.fork.t.sol`: 1 passing; deploy gas 10,030,194; predicted addresses, pool tick, LP owner, dust burn (`< 1e6` wei bound), zero-fee collect, and post-deploy `NotDeployer`/`AlreadyDone` verified; 960M LP, 40M FounderPool (5M Redeem + 35M Commitment), `lastVestMonth == 36`. Fork configs use the FDV $50k parameters (token0 ticks -160350..-75150, token1 75150..160350) and strike 108,751,725,172 wei.
  - `OracleGrowth.fork.t.sol`: 1 passing; chunks 1 → 501 → 502, first chunk 11,155,617 gas, second 56,349 gas; swap bumps cardinality to 502; observe after 3,600s works.
  - `Integration.fork.t.sol`: 3 passing; real fee flow (140 WBNB swap → 0.238 WBNB LP fees → 90/5/3/2 split); settlement at month 37 / epoch 159 on the real SwapRouter and Pool with the first Commitment tranche (35M/60 = 583,333.333333333333333333) synced before BP1; BP1 split, full vest at month 96 and founder claim verified; below-minSpend wait/retry; circuit-breaker skip after a >487-tick rise.
- Slither 0.11.6 rerun at `15caea0` (`slither . --compile-force-framework foundry`): **105 results / 20 detector classes** (5 High-impact / 32 Medium / 29 Low / 39 Informational), **no High-confidence High or Medium** findings. The 5 High-impact results are Medium-confidence false positives/known patterns (weak-prng on `_meanTick` floor modulo, incorrect-exp on OZ `Math.mulDiv`, 3 reentrancy-balance on lock-guarded `BurnEngine.settleEpoch`). FounderPool/FounderLock results are benign (`incorrect-equality` on intentional month-key merge, `divide-before-multiply` on unchanged BP1 floor order, `reentrancy-no-eth` on custom-locked functions, `uninitialized-local` default zero, bounded `costly-loop`, `timestamp` schedule comparisons); triaged in the HQ audit folder. Earlier run at `a981508`: 65 results / 14 classes. Aderyn retired upstream and was not run.

Fork tests are skipped automatically when `RUN_FORK_TESTS` is not set. The fork suite uses real PancakeSwap v3 contracts; do not replace it with mocks when checking deployment behavior. Local unit/invariant tests use test-only mocks (`test/mocks/`) for NPM/pool/router/FounderPool/token callbacks.

## What can go wrong after deployment

There is no admin, pause, or upgrade. If a bug appears after deployment, the only options are disclosure, monitoring, and documenting the limitation; the contracts cannot be patched. That is why the deployment commit must equal the audited commit and why Gate 0 exists.
