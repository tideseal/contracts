# Deployment Runbook

> Status: pre-audit, not deployed. Do not run the mainnet steps until Gate 0 closes. Mainnet keys never go into Codespaces, this repository, or chat.

## Gate 0 prerequisites

All of these must be true before a mainnet transaction is sent:

- [ ] Independent human review or audit over the frozen commit with no open Critical or High findings.
- [ ] Audit funding or a letter of intent secured, and the audit report or status linked from the org README.
- [ ] Final parameters frozen and the audit commit recorded here; the deployment commit equals the audited commit.
- [ ] FeeVault ownership verification, full ownership map, and a fork/testnet deployment simulation completed, including a dry run of `script/Deploy.s.sol` with the final config and intended deployer address. A local-fork broadcast of the frozen script and a chain-97 simulation are recorded in [`docs/DEPLOY-REHEARSAL.md`](DEPLOY-REHEARSAL.md); that rehearsal used placeholder vaults and does not close this item. A real chain-97 testnet deploy was done on 2027-01-01: TSEA `0xa35FF33c514eD95738F3931d5C68b4c7476F037d`, Bootstrap `0x603BbA0406543C83f0c6F5595852C39A77066EB7`, pool `0x4c182A89e832B3775B533D9D74E05a754fB748CF`, tx3 `0xf62a23a5ec052da4fa6c4a739e22046d4b200f687dd3f7b7aa8fbf4ed3ee93ff` (testnet only, not mainnet).
- [ ] Three separate Safe multisigs (OpsVault, BountyVault, CommunityVault), each with 3 to 5 owners (founder plus 2 to 4 independent signers), threshold at least 2, founder signature required by the Safe Guard (pending [PR #10](https://github.com/tideseal/contracts/pull/10)), Safe 1.5.0 SafeL2, addresses published before deployment. See [`docs/multisig/`](multisig/README.md) and the SEAL [Multisig for Protocols](https://frameworks.securityalliance.org/multisig-for-protocols/overview/) framework.
- [ ] Founder-approved allocation and S5-flex schedule published: 4% founder pool = 0.5% Redeem (5,000,000 TSEA) + 3.5% Commitment (35,000,000 TSEA), LP 960,000,000 TSEA (96%), total 1,000,000,000; no voting rights or special class. Redeem: founder-only, fixed strike, months 13..60 with cumulative carry-forward eligibility (0 for m<=12, floor(5,000,000e18*(m-12)/48) for 13..59, full at m>=60), unexercised Redeem burnable by anyone from month 61, per-exercise vesting in FounderLock (cliff 12 + linear 48 months; max horizon month 120). Commitment: 36-month cliff, 60 monthly tranches at months 37..96, claimable from month 37.
- [ ] Off-chain policies published (spec v1.5): E2 (founder/contributor pay from OpsVault capped at 40% of the OpsVault WBNB balance at the start of the calendar month, excluding E4 Tide POL funds; from Gate 1; invoice + co-signer; WBNB/stable not TSEA; no contract code), E4 (Tide POL via OpsVault after launch/Gate 1, up to 20% of monthly WBNB inflow: half buys TSEA, then that TSEA and the other half are paired into a wide-range TSEA/WBNB LP position held by the OpsVault Safe; no POL buy within 60 minutes before a BurnEngine epoch boundary; monthly disclosure; not a price floor).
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

These addresses match the official PancakeSwap v3 deployment page (`developer.pancakeswap.finance/contracts/v3/addresses`, checked 1 January 2027): PancakeV3Factory, SwapRouter (v3), and NonfungiblePositionManager.

Verify the external contracts on-chain before deployment:

```bash
cast call 0x1b81D678ffb9C0263b24A97847620C99d213eB14 "WETH9()(address)" --rpc-url $BSC_RPC_URL
# expected: 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c
cast call 0x1b81D678ffb9C0263b24A97847620C99d213eB14 "factory()(address)" --rpc-url $BSC_RPC_URL
# expected: 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865
cast call 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364 "factory()(address)" --rpc-url $BSC_RPC_URL
# expected: 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865
cast call 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364 "WETH9()(address)" --rpc-url $BSC_RPC_URL
# expected: 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c
cast call 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865 "feeAmountTickSpacing(uint24)(int24)" 2500 --rpc-url $BSC_RPC_URL
# expected: 50
cast code 0x1b81D678ffb9C0263b24A97847620C99d213eB14 --rpc-url $BSC_RPC_URL | grep -o "63db3e2198" | head -1
# expected selector present: exactOutputSingle with deadline
```

The deployment script repeats the `factory()` / `WETH9()` / `feeAmountTickSpacing(2500) == 50` checks on-chain before broadcasting and aborts on any mismatch (`PrecheckFailed`).

The SmartRouter at `0x13f4EA...` uses 7-field single-hop structs without `deadline` and has a different selector. Using it as `swapRouter` would make `BurnEngine.settleEpoch()` revert at the swap. `DeployLib.validateConfig` rejects the SmartRouter explicitly (`SmartRouterNotAllowed`).

## Parameters to freeze

The deployment constants live in `script/DeployLib.sol` and are the single source of truth for `script/Deploy.s.sol` and `test/DeployScript.t.sol`. The script builds all 23 fields of `Bootstrap.DeployConfig` from that library; no field is hand-encoded in a transaction.

- Pinned external addresses: WBNB, PancakeV3Factory, NPM, SwapRouter v3 (table above).
- Range single edit point: `TOKEN0_TICK_LOWER = -160350`, `TOKEN0_TICK_UPPER = -38250` (founder-approved ~$10B upper FDV target, decision 1A on 1 Jan 2027).
  - TSEA = token0 (`tsea < wbnb`): `tickLower = -160350`, `tickUpper = -38250`, `expectedTick = -160350` (single-sided TSEA starts at `tickLower`).
  - TSEA = token1 (`tsea > wbnb`): `tickLower = 38250`, `tickUpper = 160350`, `expectedTick = 160350` (derived as `[-TOKEN0_TICK_UPPER, -TOKEN0_TICK_LOWER]`; single-sided TSEA starts at `tickUpper`).
  - Orientation is chosen automatically from the predicted TSEA CREATE address versus WBNB.
- Launch `sqrtPriceX96` is derived as `TickMath.getSqrtRatioAtTick(expectedTick)`: `26127488260606905400530315` (token0, tick -160350) or `240248954387660391812425877369667` (token1, tick 160350). Upper-bound `sqrtPriceX96`: `11703962287703152863996140672` (token0, tick -38250) or `536322792323225456441297406533` (token1, tick 38250).
- `strikePerTokenWei = 108,751,725,172` (constant `STRIKE_PER_TOKEN_WEI`), the TickMath-derived WBNB-per-TSEA quote at the launch tick in both orientations. Upper-bound strike: `21,822,608,427,667,810` wei per TSEA (TickMath-derived at tick -38250 / 38250 in both orientations). `validateConfig` / `validateShape` reject any config whose strike is not exactly the TickMath quote, and `validateConfig` also asserts the known strike equals the derived quote for both orientations (`KnownStrikeMismatch`).
- Effective upper FDV at BNB $458: **$9,994,754,659.87** (target $10,000,000,000; tick-rounded down by ≤ 0.5%). Simulation for the 960M single-sided LP: max WBNB at the range top ~46,767.34 WBNB (~$21.42M at $458); launch depth nearly unchanged.
- BurnEngine parameters: the frozen table below.
- Allocation (S5-flex, 4% founder pool): 960,000,000 LP (96%) / 5,000,000 Redeem (0.5%) / 35,000,000 Commitment (3.5%).

**Upper range history and edits.** The active `TOKEN0_TICK_UPPER = -38250` is the founder-approved ~$10B FDV target (1 Jan 2027), superseding the earlier $250,000,000 example (effective $249,635,084.13; token0 tick -75150 / token1 tick 75150). If the upper range changes again, edit only `TOKEN0_TICK_UPPER` in `script/DeployLib.sol`: the token1 range follows by negation and the boundary/sqrtPrice/strike validation is recomputed from constants. Then update the pinned upper-range expectations in `test/DeployScript.t.sol`, `test/DeploymentParams.t.sol` and this document, and re-run `forge test` and `forge fmt --check`. If the launch tick (`TOKEN0_TICK_LOWER`) ever changes, update `STRIKE_PER_TOKEN_WEI` from the TickMath quote as well; validation fails loudly if the known strike no longer matches either launch tick.

The Rust CLI remains an optional off-chain generator/check for the final BNB/USD snapshot (separate `tideseal/tools` repository); do not copy its output into a hand-encoded transaction:

```bash
cargo run -p tideseal-cli -- bootstrap-config \
  --fdv-start-usd 50000 --fdv-end-usd 10000000000 \
  --bnb-usd 458 --token-position token0
```

Spec v1.5 deployment parameters (TSEA = token0, BNB $458 snapshot):

| Field | Value |
|---|---|
| Initial FDV target | $50,000 (both orientations tick-rounded **down**, ≤ 0.5% below target) |
| Effective launch FDV | $49,808.29 |
| Active upper FDV target | $10,000,000,000 (founder-approved 1 Jan 2027; supersedes the $250,000,000 example) |
| Effective range upper FDV | $9,994,754,659.87 |
| Price target | $0.00005 per TSEA |
| `tickLower` / `tickUpper` | `-160350` / `-38250` |
| `expectedTick` | `-160350` |
| `sqrtPriceX96` (launch) | `26127488260606905400530315` |
| Upper `sqrtPriceX96` (tick -38250) | `11703962287703152863996140672` |
| `strikePerTokenWei` (launch) | `108,751,725,172` wei per whole TSEA (from effective launch tick) |
| Upper strike (tick -38250) | `21,822,608,427,667,810` wei per whole TSEA |
| Max WBNB at range top (960M LP simulation) | ~46,767.34 WBNB (~$21.42M at BNB $458) |
| Allocation (S5-flex, 4% founder pool) | 960,000,000 LP (96%) / 5,000,000 Redeem (0.5%) / 35,000,000 Commitment (3.5%) |
| Full Redeem cost at this strike | `5,000,000e18 * 108,751,725,172 / 1e18 = 543,758,625,860,000,000` wei = **0.54375862586 BNB** |

For TSEA = token1 the same inputs produce `tickLower = 38250`, `tickUpper = 160350`, `expectedTick = 160350`, launch `sqrtPriceX96 = 240248954387660391812425877369667`, upper `sqrtPriceX96` (tick 38250) = `536322792323225456441297406533`; strike (`108,751,725,172`), upper strike (`21,822,608,427,667,810`) and effective FDVs are identical. Token1 ticks are ceil-aligned so FDV still rounds down. The script derives this orientation automatically from the predicted TSEA address (`tickLower = -TOKEN0_TICK_UPPER`, `tickUpper = -TOKEN0_TICK_LOWER`) and builds the matching `DeployConfig`; `DeployLib.validateConfig` rejects `expectedTick` not at the single-sided boundary, any `sqrtPriceX96` other than `TickMath.getSqrtRatioAtTick(expectedTick)`, or any strike other than the TickMath quote. Never derive the strike from the raw target price if the TickMath quote gives an effective FDV below target; update the constants and re-run the tests if the final BNB/USD snapshot changes.

**Founder acceptance — residual Medium spot-push fail-closed (1 Jan 2027, decision 2A).** A spot-price push near the epoch boundary that moves the executable price beyond the settlement slippage tolerance (about 1.25% / 0.73% at the caps) makes `SwapRouter.exactOutputSingle` revert because `desiredOut` cannot be filled within `amountInMax` / the spend cap. The epoch fails closed: no buy, no partial fill, no fallback route; after the 30-minute window the epoch expires without a buy and the WBNB reservoir stays in the engine. The founder accepted and documented this residual Medium risk on 1 Jan 2027 for review by the independent auditor. It is not fixed and is not a security guarantee.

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

### Deterministic deployment script (replaces manual encoding)

Use `script/Deploy.s.sol` with `script/DeployLib.sol` (deep-audit finding L-03). The script replaces manual ABI encoding of the 23-field `Bootstrap.DeployConfig`: it validates the config, predicts every CREATE address, checks the Factory before broadcasting, deploys `Bootstrap` and `BurnEngineDeployer`, calls `Bootstrap.deploy(cfg)`, verifies the resulting state, and logs a deployment record.

Required environment variables (public addresses only; no keys):

```bash
export TIDESEAL_OPS_VAULT=0x...        # Ops Safe (threshold at least 2; founder + 2 to 4 independent signers)
export TIDESEAL_BOUNTY_VAULT=0x...     # Bounty Safe (threshold at least 2; founder + 2 to 4 independent signers)
export TIDESEAL_COMMUNITY_VAULT=0x...  # Community Safe (threshold at least 2; founder + 2 to 4 independent signers)
export TIDESEAL_FOUNDER=0x...          # founder address
export DEPLOYER=0x...                  # deployer EOA address (public), controlled by the signing wallet
export BSC_RPC_URL=https://...         # archive-capable BSC RPC; use a private/MEV-protected endpoint for broadcast
```

Dry run (no key, no transaction; `--sender` is the deployer address that will sign):

```bash
forge script script/Deploy.s.sol:Deploy --rpc-url $BSC_RPC_URL --sender $DEPLOYER
```

Broadcast (hardware wallet or keystore account is recommended; the signing key never enters this repository or script):

```bash
forge script script/Deploy.s.sol:Deploy --rpc-url $PRIVATE_BSC_RPC --ledger --sender $DEPLOYER --broadcast
# or:
forge script script/Deploy.s.sol:Deploy --rpc-url $PRIVATE_BSC_RPC --account deployer --sender $DEPLOYER --broadcast
```

Signing material comes only from the Foundry CLI/wallet (`--ledger`, `--trezor`, `--account`, or `--private-key` supplied at run time from the clean signing machine's environment). Never hardcode a key, commit a key, or place a key in `.env` files or Codespaces. `--private-key` is the least preferred option; keep it out of shell history and process listings. Always pass `--sender $DEPLOYER` explicitly so the script caller (`msg.sender`), predicted addresses, and broadcast sender are the same address.

> **Multi-transaction warning / front-run mitigation.** `forge script --broadcast` sends **three sequential transactions** from the deployer: (1) deploy `Bootstrap`, (2) deploy `BurnEngineDeployer(address(bootstrap))`, (3) call `Bootstrap.deploy(cfg)`. The three transactions are not atomic as a group. For front-run protection, use a private / MEV-protected BSC RPC endpoint or an atomic orchestration (for example a deployer-controlled bundle), and do not reuse the deployer key concurrently. If the deployer nonce changes between simulation and broadcast, the predicted-address check aborts the simulation; if the nonce changes after simulation, Bootstrap lands at a different address than predicted and `Bootstrap.deploy` reverts `AddressMismatch` (the first two transactions only leave an unused Bootstrap and helper; no protocol contract is usable). Re-simulate from the new nonce; never send the three transactions by hand.

What the script does, in order:

1. Requires chain ID 56 and code at the canonical WBNB, PancakeV3Factory, NPM and SwapRouter addresses. It also checks on-chain wiring: `SwapRouter.factory() == Factory`, `SwapRouter.WETH9() == WBNB`, `NPM.factory() == Factory`, `NPM.WETH9() == WBNB`, and `Factory.feeAmountTickSpacing(2500) == 50`; any mismatch reverts `PrecheckFailed` before broadcasting.
2. Reads `deployer = msg.sender` (the script caller, from `--sender` or the sole signer) and `nonce = vm.getNonce(deployer)`. Predicts `Bootstrap = CREATE(deployer, nonce)`, `BurnEngineDeployer = CREATE(deployer, nonce + 1)`, `TSEA = CREATE(Bootstrap, 1)`, `FeeRouter = CREATE(Bootstrap, 2)`, `FounderPool = CREATE(Bootstrap, 3)`, `FounderLock = CREATE(Bootstrap, 4)`, `FeeVault = CREATE(Bootstrap, 5)`, and `BurnEngine = CREATE(BurnEngineDeployer, 1)`.
3. Runs every pre-broadcast check before `vm.startBroadcast()` (a failure aborts with no transaction sent):
   - no code already exists at the predicted Bootstrap, BurnEngineDeployer, TSEA or FeeVault addresses;
   - `DeployLib.requirePoolAbsent`: `Factory.getPool(predictedTSEA, WBNB, 2500) == address(0)`; a pre-existing pool reverts `PoolAlreadyExists`;
   - participant addresses are nonzero and distinct (three vaults pairwise distinct, founder distinct from the vaults, vaults not the deployer);
   - builds the full 23-field `DeployConfig` for the predicted orientation with `DeployLib.buildMainnetConfig` and runs `DeployLib.validateConfig`: canonical addresses (SmartRouter rejected explicitly), tick spacing/bounds, `expectedTick` exactly at the single-sided boundary, `sqrtPriceX96 == TickMath.getSqrtRatioAtTick(expectedTick)`, strike equal to the TickMath-derived quote and the known constant, and the frozen BurnEngine parameters.
4. Broadcasts the three transactions with `vm.startBroadcast()` / `vm.stopBroadcast()`. `new Bootstrap()` and `new BurnEngineDeployer(address(bootstrap))` must land at the predicted addresses.
5. In the Forge simulation, runs `DeployLib.verifyDeployment` and the mainnet factory linkage check (`Factory.getPool(TSEA, WBNB, 2500) == bootstrap.pool()`) and logs the deployment record (`TIDESEAL_DEPLOY_RECORD_JSON` plus key/value lines: addresses, tokenId, launchTime, ticks, sqrtPriceX96, strike, engine params, token ordering; public data only, no secrets). Because Forge executes the script body in simulation before sending the recorded transactions, re-run read-only verification against the live chain after the transactions confirm (step 6).
6. Re-run read-only verification (no key, no transaction, no broadcast):

```bash
forge script script/Deploy.s.sol:Deploy \
  --sig "verify(address,address,address,address,address,address)" \
  <BOOTSTRAP> <BURN_ENGINE_DEPLOYER> <OPS_VAULT> <BOUNTY_VAULT> <COMMUNITY_VAULT> <FOUNDER> \
  --rpc-url $BSC_RPC_URL
```

`verify(...)` rebuilds the expected config from the pinned constants and the supplied addresses, re-runs `validateConfig`, then checks the live deployment with `DeployLib.verifyDeployment` and factory linkage. It reverts with `VerifyFailed(field)` on the first mismatch.

Inside the third transaction, `Bootstrap.deploy(cfg)` (callable once by the Bootstrap deployer):

- `TSEA` is deployed (Bootstrap nonce 1) and the full 1,000,000,000 TSEA supply is minted to Bootstrap.
- `FeeRouter` (nonce 2), `FounderPool` (nonce 3), `FounderLock` (nonce 4) are deployed and checked against their predicted addresses.
- The TSEA/WBNB pool is created and initialized at `sqrtPriceX96` via `NPM.createAndInitializePoolIfNecessary`; the current tick must equal `expectedTick` and the current sqrt price must equal `sqrtPriceX96`. If a pool for (TSEA, WBNB, 2500) already exists at another price or tick (for example a pre-created wrong pool), that call returns the existing pool unchanged and Bootstrap reverts `PoolTickMismatch` / `PoolPriceMismatch`; the whole transaction, including the TSEA CREATE, is rolled back atomically. The script's pre-broadcast `getPool == 0` check catches a pre-existing pool before any transaction is sent.
- `BurnEngine` is deployed through `BurnEngineDeployer` (helper nonce 1) and must land at the predicted address.
- `NPM.mint` mints the 960,000,000 TSEA single-sided LP NFT directly to the predicted `FeeVault` address with the configured range. Bootstrap records the returned `tokenId`; the caller does **not** receive the NFT.
- `FeeVault` is deployed (Bootstrap nonce 5) with the immutable `tokenId`; its constructor verifies `ownerOf(tokenId) == FeeVault`, pair, and fee tier.
- 40,000,000 TSEA is sent to `FounderPool` (5,000,000 Redeem + 35,000,000 Commitment).
- Any TSEA dust left in Bootstrap (from single-sided mint rounding) is burned.
- `TidesealDeployed` is emitted. Bootstrap and `BurnEngineDeployer` are single-use afterward.

What `DeployLib.verifyDeployment` / `verify(...)` check after deployment: `bootstrap.done == true`; deployer recorded; predicted addresses for TSEA/FeeRouter/FounderPool/FounderLock/FeeVault/BurnEngine; `BurnEngineDeployer.controller == Bootstrap` and `used == true`; total supply within 1e6 wei of 1,000,000,000 TSEA; zero TSEA left in Bootstrap, FeeVault, FounderLock; 40,000,000 TSEA in FounderPool; LP pool TSEA balance within 1e6 wei of 960,000,000; pool pair/fee/`slot0` tick and `sqrtPriceX96` (active pool liquidity is >0 for token0 at tickLower and **0 for token1 at tickUpper** at launch by v3 range semantics; no active-liquidity assertion is made); LP NFT owner == FeeVault, pair/fee/ticks/**position** liquidity > 0; `FeeVault.tokenId` == `bootstrap.tokenId`; all FeeRouter, FounderPool/FounderLock and BurnEngine immutables (including engine tick range and `tokenIsToken0`) and initial state (`lastFinalizedEpoch == 0`, `lastTwapSet == false`, Redeem 5M / Commitment 35M / `lastVestMonth == 36`); and on mainnet the Factory pool for (TSEA, WBNB, 2500) equals `bootstrap.pool()`. `verify(...)` is an **as-deployed-state** check: valid only before the first pool swap/settle or founder/lock state change (e.g., immediately after deploy and after oracle-cardinality growth), not a permanent live-state verifier.

BSC testnet (chain 97) is outside this frozen script: `Deploy.run` reverts `WrongChain` on any chain other than 56, and the pinned WBNB / NPM addresses are mainnet. A rehearsal-only chain-97 wrapper lives in `script/rehearsal/` and is documented in [`docs/DEPLOY-REHEARSAL.md`](DEPLOY-REHEARSAL.md). Do not use that wrapper for mainnet.

Observation cardinality is **not** set inside Bootstrap. Grow it with the keeper right after deployment (next section).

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
- `settleEpoch()` is sent when the phase is `window_open` and the TWAP check in the status report succeeds (`oracle_ready`): for a buy epoch `planned_spend >= minSpend` is required; a circuit-breaker skip is terminal and is sent even when `planned_spend < minSpend` (it updates the baseline). The keeper simulates the call first and reports `simulation_failed` instead of sending a reverting transaction.
- Settlement is valid only inside `[boundary, boundary + 1800s]`. Missing the window is permanent for that epoch; the reservoir stays in the engine for later epochs.
- The circuit breaker skip is a terminal outcome; do not try to "fix" a skip. Below-minSpend non-skip epochs are retryable no-ops within the same window.
- A public RPC may rate-limit `eth_call`/`eth_estimateGas`. Use a paid or archive endpoint for production keeper runs. The fork tests were run with `https://bsc-dataseed.binance.org`; `https://bsc-rpc.publicnode.com` returned Cloudflare HTTP 403 on 31 Dec 2026, so use any archive-capable BSC RPC (for example a BSC dataseed endpoint) for development.

## Post-deployment verification checklist

Publish the full list of addresses, transaction hashes, and predicted-vs-actual checks. First re-run the read-only script verification against the live chain (no key, no transaction); it checks every item marked `[script]` below and reverts with `VerifyFailed(field)` on the first mismatch:

```bash
forge script script/Deploy.s.sol:Deploy \
  --sig "verify(address,address,address,address,address,address)" \
  <BOOTSTRAP> <BURN_ENGINE_DEPLOYER> <OPS_VAULT> <BOUNTY_VAULT> <COMMUNITY_VAULT> <FOUNDER> \
  --rpc-url $BSC_RPC_URL
```

- [ ] [script] `verify(...)` completes without reverting, and the published `TIDESEAL_DEPLOY_RECORD_JSON` matches the live addresses, `tokenId`, ticks, `sqrtPriceX96`, and strike.
- [ ] [script] `TSEA.totalSupply()` equals 1,000,000,000 TSEA minus at most a few wei of dust burned by Bootstrap (`<= 1e6` wei bound; fork run observed 921 wei dust).
- [ ] [script] `TSEA.balanceOf(FounderPool)` == 40,000,000 TSEA; `redeemRemaining` == 5,000,000; `redeemExercised` == 0; `commitmentUnvested` == 35,000,000; `lastVestMonth()` == 36. `Bootstrap.LP_AMOUNT()` == 960,000,000e18; `Bootstrap.FOUNDER_POOL_AMOUNT()` == 40,000,000e18; `FounderPool.INITIAL_REDEEM()` == 5,000,000e18; `INITIAL_COMMITMENT()` == 35,000,000e18; `REDEEM_CLIFF_MONTHS()` == 12; `REDEEM_EXERCISE_END()` == 60; `COMMITMENT_CLIFF_MONTHS()` == 36; `COMMITMENT_VEST_END()` == 96. `FounderLock.CLIFF_MONTHS()` == 12, `VEST_MONTHS()` == 48, `COMMITMENT_CLIFF_MONTHS()` == 36, `MAX_REDEEM_TRANCHES()` == 48, `MAX_MONTHS()` == 120, `redeemTrancheCount()` == 0. (Manual/time-dependent: `month()` == 0 at deployment; it advances after 30 days.)
- [ ] [script] `TSEA.balanceOf(address(npm.pool()))` / LP position liquidity corresponds to 960,000,000 TSEA minus at most a few wei of single-sided mint dust; `TSEA.balanceOf(Bootstrap)`, `TSEA.balanceOf(FeeVault)` and `TSEA.balanceOf(FounderLock)` are zero.
- [ ] [script] `FeeVault.tokenId()` equals the minted token ID; `NPM.ownerOf(tokenId)` == `FeeVault`.
- [ ] [script] `FeeVault` is the LP position owner and `NPM.positions(tokenId)` reports the expected TSEA/WBNB pair, fee 2500, tickLower, tickUpper, and liquidity > 0.
- [ ] [script] Pool `slot0`: `sqrtPriceX96` equals config, current tick equals `expectedTick`, pair and fee tier match; active pool liquidity is >0 for TSEA=token0 at launch tickLower but **0 for TSEA=token1 at launch tickUpper** (v3 range semantics; LP position liquidity is checked separately > 0); `Factory.getPool(TSEA, WBNB, 2500) == pool`. (Manual/time-dependent: `observationCardinalityNext` >= 1 before growth and 16,000 after the runbook.)
- [ ] [script] `BurnEngine` immutable parameters match the frozen table (including `tickLower`, `tickUpper`, `tokenIsToken0`, and `startTime == FounderPool.launchTime`); `lastFinalizedEpoch == 0`, `lastTwapSet == false`.
- [ ] [script] `FeeRouter` immutables point to TSEA, WBNB, BurnEngine, OpsVault, BountyVault, CommunityVault.
- [ ] [script] `FounderLock` immutables point to TSEA, founder, FounderPool, launchTime.
- [ ] [script] `Bootstrap.done()` is true and `BurnEngineDeployer.used()` is true (controller == Bootstrap); no one can deploy again.
- [ ] Call `FeeVault.collect()` once (permissionless, zero fees is a no-op) and confirm it does not revert.
- [ ] Ownership map published: every contract has no owner; three Safes' signers and thresholds published; no deployer key holds any contract role.

## Fork test evidence

Run before deployment (Codespaces or local with Foundry v1.11.0):

```bash
forge test
# Any archive-capable BSC RPC works; bsc-rpc.publicnode.com returned Cloudflare 403 on 31 Dec 2026.
RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org forge test --match-path "test/fork/*" -vv
```

Latest local results on 1 January 2027 (L-03 deploy-script change + founder decisions 1A active ~$10B upper range and 2A spot-push acceptance; S5-flex + 4% founder pool; local Windows environment, no BSC RPC):

- Unit + invariants: **150 unit test functions + 4 invariant suites (11 invariant functions)** passing without fork env (previous 122 + DeployScript 22: `DeployScriptTest` 20 including 1 fuzz + `DeployDryRunTest` 2). Breakdown: TSEA 9, FeeVault 14, FeeRouter 9, FounderPool/FounderLock 44, BurnEngine 18, Bootstrap 11, BurnEngineOrientation 4, DeploymentParams 3, Reentrancy 9, QuoteMath 2, BurnEngineBounds 5, DeployScript/DryRun 22. `forge test` reports **154 passed, 0 failed, 5 skipped (159 total)**. `forge fmt --check` is clean. `forge build --sizes` shows every contract under EIP-170 with unchanged runtime sizes (no `src/` logic change by L-03; only a comment-only `FounderPool` NatSpec edit: Bootstrap 20,258; BurnEngine 7,716; BurnEngineDeployer 9,913; FeeRouter 1,919; FeeVault 1,125; FounderLock 2,848; FounderPool 4,068; TSEA 1,744 bytes runtime). Includes 4 fuzz tests (512 runs each): TSEA, FeeVault, FeeRouter, and `DeployLib.strikeAtTick` vs the direct TickMath quote. Invariants cover FeeRouter conservation; FounderPool/FounderLock solvency/accounting (S5-flex tranche cap, entitlement bound, Commitment cliff, `lastVestMonth` in [36, 96], redeem buckets ≤ 5M); BurnEngine supply/WBNB/epoch-finality; and Bootstrap one-shot/atomicity/params/no-admin with the 40M FounderPool / 960M LP split. Each invariant function executes 64 runs × 64 calls (4,096 calls, 0 reverts).
- Deploy-script tests (`test/DeployScript.t.sol`): pinned canonical BSC addresses (WBNB, Factory, NPM, SwapRouter; SmartRouter rejected), both orientation ranges/tick alignment/boundary relation, exact launch sqrtPriceX96 and upper sqrt prices, strike equal to the TickMath-derived quote in both orientations (effective launch FDV $49,808.29, active upper FDV $9,994,754,659.87 at tick -38250 / 38250, full Redeem cost 0.54375862586 BNB), predicted CREATE addresses nonzero/distinct and equal to `vm.computeCreateAddress` (incl. nonces 0, 127, 128, 1000), 23-field config build for both orientations, invalid-config rejection (zero/noncanonical addresses, SmartRouter, non-distinct vaults/founder, bad ticks, boundary/sqrtPrice/strike mismatch, invalid and noncanonical engine params, noncanonical range), and a local mock dry-run (`DeployDryRunTest` 2 tests) that predicts addresses, runs `requirePoolAbsent`, executes the three CREATE steps, checks factory linkage, runs `verifyDeployment`, parses the deployment-record JSON with `vm.parseJson` (36 keys, values checked), rejects wrong deployer/config fields/replay, and confirms `requirePoolAbsent` aborts once the pool exists. The dry-run uses test mocks; the real PancakeSwap v3 path remains covered by the fork suite.
- Final verification at `eafd1d2` (1 Jan 2027): BSC fork suite **5 passed, 0 failed, 0 skipped** in Codespace (`BSC_RPC_URL=https://bsc-dataseed.binance.org`; publicnode returned Cloudflare 403) with the active $10B range — Bootstrap deploy gas 17,017,648; OracleGrowth chunks 1→501→502, first 500-slot chunk 11,692,840 gas; 3 integration tests passed. GitHub Actions `CI` run `53018671152` on `eafd1d2`: **success** (fmt, build --sizes, test). Slither 0.11.6 rerun at `eafd1d2` (`--exclude-dependencies --filter-paths "test/"`): **74 results / 17 detector classes** (4 High-impact/Medium-confidence, 3 Medium-impact/High-confidence, 20 Medium/Medium, 29 Low/Medium, 16 Informational/High, 2 Informational/Medium); all 7 High/Medium-impact results triaged known false positives/design checks (weak-prng on `_meanTick` floor modulo, 3 reentrancy-balance on lock-guarded `settleEpoch`, incorrect-equality on same-month merge, `desiredOut == 0`, `liquidity == 0`); no unfixed Critical/High.

Historical fork-pass results at commit `15caea0` (31 December 2026, S5-flex + 4% founder pool, old $250M range; superseded by the `eafd1d2` results above and kept as history):

- Unit + invariants at `15caea0`: **122 unit test functions + 4 invariant suites (11 invariant functions)** passing without fork env (TSEA 9, FeeVault 14, FeeRouter 9, FounderPool/FounderLock 44, BurnEngine 18, Bootstrap 11, BurnEngineOrientation 3, DeploymentParams 3, Reentrancy 9, QuoteMath 2). `forge test` reported **126 passed, 0 failed, 5 skipped (131 total)**. GitHub Actions `CI` run `52989188236` on `15caea0`: success (fmt, build --sizes, test).
- S5-flex founder tests: `test/FounderPool.t.sol` has 44 tests covering cumulative carry-forward eligibility, `OverQuota`/`WindowClosed`/`NotExpired`, expiry at m61 with Commitment untouched, per-tranche vesting boundaries (m13/m24/m60), same-month merge and 48-tranche cap, Commitment month-by-month sync 37..96, claims from m37, no double claim, and BP1 at m37/m60/m96/after-expiry/empty-pool plus the exact month-37 BP1 example for T = 5,000,000 and K = 35,000,000.
- BSC fork tests: **5 passed, 0 failed, 0 skipped at `15caea0`** in Codespace (`RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org forge test --match-path "test/fork/*" -vv`; `bsc-rpc.publicnode.com` returned Cloudflare HTTP 403 at run time).
  - `Bootstrap.fork.t.sol`: 1 passing; deploy gas 10,030,194; predicted addresses, pool tick, LP owner, dust burn (`< 1e6` wei bound), zero-fee collect, and post-deploy `NotDeployer`/`AlreadyDone` verified; 960M LP, 40M FounderPool (5M Redeem + 35M Commitment), `lastVestMonth == 36`. Fork configs at `15caea0` used the FDV $50k launch parameters and the then-active $250M upper example (token0 ticks -160350..-75150, token1 75150..160350) and strike 108,751,725,172 wei; the current fork tests are updated to the founder-approved $10B active range (token0 -160350..-38250, token1 38250..160350) but were not rerun.
  - `OracleGrowth.fork.t.sol`: 1 passing; chunks 1 → 501 → 502, first chunk 11,155,617 gas, second 56,349 gas; swap bumps cardinality to 502; observe after 3,600s works.
  - `Integration.fork.t.sol`: 3 passing; real fee flow (140 WBNB swap → 0.238 WBNB LP fees → 90/5/3/2 split); settlement at month 37 / epoch 159 on the real SwapRouter and Pool with the first Commitment tranche (35M/60 = 583,333.333333333333333333) synced before BP1; BP1 split, full vest at month 96 and founder claim verified; below-minSpend wait/retry; circuit-breaker skip after a >487-tick rise.
- Slither 0.11.6 rerun at `15caea0` (`slither . --compile-force-framework foundry`): **105 results / 20 detector classes** (5 High-impact / 32 Medium / 29 Low / 39 Informational), **no High-confidence High or Medium** findings. The 5 High-impact results are Medium-confidence false positives/known patterns (weak-prng on `_meanTick` floor modulo, incorrect-exp on OZ `Math.mulDiv`, 3 reentrancy-balance on lock-guarded `BurnEngine.settleEpoch`). FounderPool/FounderLock results are benign (`incorrect-equality` on intentional month-key merge, `divide-before-multiply` on unchanged BP1 floor order, `reentrancy-no-eth` on custom-locked functions, `uninitialized-local` default zero, bounded `costly-loop`, `timestamp` schedule comparisons); triaged. Earlier run at `a981508`: 65 results / 14 classes. Aderyn retired upstream and was not run.

Fork tests are skipped automatically when `RUN_FORK_TESTS` is not set. The fork suite uses real PancakeSwap v3 contracts; do not replace it with mocks when checking deployment behavior. Local unit/invariant tests use test-only mocks (`test/mocks/`) for NPM/pool/router/FounderPool/token callbacks.

## What can go wrong after deployment

There is no admin, pause, or upgrade. If a bug appears after deployment, the only options are disclosure, monitoring, and documenting the limitation; the contracts cannot be patched. That is why the deployment commit must equal the audited commit and why Gate 0 exists.
