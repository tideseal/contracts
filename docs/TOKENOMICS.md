# TIDESEAL Tokenomics

> Status: pre-audit, not deployed. Parameters here describe the contracts in this repository; the final deployment record will be published after Gate 0 closes. TSEA is a meme coin with no intrinsic value and no expectation of financial return.

## Token

| Field | Value |
|---|---|
| Name | TIDESEAL |
| Ticker | TSEA (backup: TDSEA) |
| Chain | BNB Smart Chain (BEP-20) |
| Total supply | 1,000,000,000 TSEA minted once at deployment, 18 decimals. After the single-sided LP mint, `Bootstrap` burns leftover wei dust, so post-deploy `totalSupply()` is 1,000,000,000 minus that dust (`<= 1e6` wei bound; open PR #11 local-fork rehearsal observed 888 wei). |
| Contract | `src/TSEA.sol` (OpenZeppelin ERC20 5.7.0, Solidity 0.8.30) |
| Powers | Fixed supply; holders can only burn their own tokens via `burn(uint256)`. The token contract exposes no owner, mint, pause, blacklist, tax, or proxy functions. |
| License | MIT, except `src/libraries/TickMath.sol` (GPL-2.0-or-later, ported from Uniswap v3-core) |

There is no presale and no public sale. The only non-liquidity allocation is the 4% FounderPool described below (founder-approved allocation and S5-flex schedule of 31 December 2026: 96% LP / 0.5% Redeem / 3.5% Commitment). FounderPool and FounderLock tokens are ordinary TSEA: there is no voting right, no special share class, and no separate token.

## Allocation

| Bucket | TSEA | Share | Where it sits |
|---|---:|---:|---|
| Launch liquidity | 960,000,000 | 96% | Single-sided PancakeSwap v3 TSEA/WBNB LP NFT held by `FeeVault` (minus the wei dust Bootstrap burns) |
| Redeem | 5,000,000 | 0.5% | `FounderPool`, founder-only exercise at a fixed strike in months 13..60; per-exercise vesting in `FounderLock` |
| Commitment | 35,000,000 | 3.5% | `FounderPool`, 36-month cliff then 60 monthly tranches (months 37..96) into `FounderLock` |
| **Total** | **1,000,000,000** | **100%** | |

`FeeVault` has no function to transfer, approve, decrease, or increase the LP position. `collect()` only forwards trading fees to `FeeRouter` and calls `route()`.

## Pool and initial price

- Venue: PancakeSwap v3, TSEA/WBNB, fee tier `2500` (0.25%), tick spacing `50`.
- On-chain addresses (BNB Smart Chain):
  - Factory: `0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865`
  - NonfungiblePositionManager: `0x46A15B0b27311cedF172AB29E4f4766fbE7F4364`
  - WBNB: `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c`
  - **SwapRouter (used by BurnEngine): `0x1b81D678ffb9C0263b24A97847620C99d213eB14`**
    - This is the PancakeSwap v3 SwapRouter with 8-field `exactInputSingle`/`exactOutputSingle` structs that include `deadline` (selectors `0x414bf389` / `0xdb3e2198`).
    - Do **not** use the SmartRouter at `0x13f4EA83D0bd40E75C8222255bc855a974568Dd4`: its single-hop structs omit `deadline` and have different selectors.
- Price snapshot: BNB = $458. Initial FDV target **$50,000** gives $0.00005 per TSEA. Tick alignment rounds FDV **down** for both token orientations (at most 0.5% below target), and the strike is derived from the effective launch tick, not the raw target price.
- Active range with TSEA as token0 (TSEA address < WBNB): `tickLower = -160350`, `tickUpper = -38250`, `expectedTick = -160350`, launch `sqrtPriceX96 = 26127488260606905400530315`.
- Active range with TSEA as token1 (TSEA address > WBNB): `tickLower = 38250`, `tickUpper = 160350`, `expectedTick = 160350`, launch `sqrtPriceX96 = 240248954387660391812425877369667` (TSEA-per-WBNB ticks are ceil-aligned so FDV still rounds down). Both orientations produce the same effective FDV and strike.
- Effective values at this snapshot: launch FDV **$49,808.29** (tick −160350 / 160350); active LP range upper FDV target **$10,000,000,000**, effective **$9,994,754,659.87** at tick −38250 / 38250 (upper strike `21,822,608,427,667,810` wei per TSEA; round-trip upper `sqrtPriceX96` `11703962287703152863996140672` / `536322792323225456441297406533`; max WBNB at the range top ~46,767 WBNB ≈ $21.42M at BNB $458; launch depth nearly unchanged). The upper target was raised from the earlier $250,000,000 example (effective $249,635,084.13, tick −75150 / 75150) by founder decision 1A on 1 Jan 2027.
- Effective LP fee: PancakeSwap v3 keeps a protocol share of swap fees. At its 68% LP share the 0.25% tier yields about 0.17% for LPs. The fork integration test measures 0.238 WBNB of LP fees on a 140 WBNB swap (0.25% × 68%).
- Redeem strike (BNB wei per whole TSEA): **`108,751,725,172`** at the $458 snapshot (about 0.00000010875 BNB = $0.0000498 per TSEA, from the effective launch tick).

## Fee flow

`FeeVault.collect()` is permissionless. It collects all LP fees straight to `FeeRouter` and calls `FeeRouter.route()` in the same transaction.

`FeeRouter.route()` is permissionless and deterministic:

| Side | Rule |
|---|---|
| TSEA fees | 100% burned immediately |
| WBNB fees | 90% `BurnEngine` (buyback reservoir), 5% `OpsVault`, 3% `BountyVault`, 2% `CommunityVault` |
| Rounding | WBNB dust after flooring the three percentages goes to `BurnEngine` |

There is no LP top-up in v1 and no arbitrary call path. The three vaults are meant to be separate 2-of-3 Safes; their addresses are fixed in `FeeRouter` at deployment and must be published before deployment.

## Tide Engine (BurnEngine v1)

`BurnEngine` is ownerless and deterministic. Anyone may call `settleEpoch()`.

### Parameters

| Parameter | Value |
|---|---:|
| `epochDuration` | 7 days |
| `twapWindow` | 3,600 seconds (60 minutes) |
| `maxSettleDelay` | 1,800 seconds (30 minutes) |
| `minSpend` | 0.05 WBNB |
| `spendBps` | 2,500 (25% of the WBNB reservoir) |
| `maxSpendPerEpoch` | 2 WBNB |
| `maxBuyPerEpoch` | 5,000,000 TSEA (hard output cap) |
| `maxSlippageBps` | 150 (1.5%) |
| `maxTwapRiseTicks` | 487 ticks (about +5% TSEA price) |
| `deadlineWindow` | 300 seconds |
| Pool fee used in quotes | 25 bps (0.25%) |

### Settlement rules

1. Epochs are counted from `startTime = launchTime`. Before the first boundary (`startTime + 7 days`) settlement reverts `TooEarly`.
2. Only the most recent completed boundary can be settled. Let `k = floor((now - startTime) / epochDuration)` and `delta = now - (startTime + k * epochDuration)`. If `k <= lastFinalizedEpoch`, settlement reverts `NothingToSettle`.
3. If `delta > maxSettleDelay`, the epoch is expired: `lastFinalizedEpoch = k`, `EpochExpired` is emitted, nothing is bought, and the reservoir and TWAP baseline stay unchanged. Expired value does not roll into the next epoch.
4. Otherwise the engine reads `pool.observe([delta + 3600, delta])`, computes the arithmetic-mean tick over the 60 minutes ending at the boundary, and normalizes it to a TSEA-in-WBNB tick.
5. Circuit breaker: if a TWAP baseline exists and the normalized TSEA tick rose by more than 487 ticks since the last finalized (buy or skip) epoch, the epoch is skipped as terminal: `lastFinalizedEpoch = k`, `lastTseaTick = tseaTick`, `EpochSkipped` is emitted, and no WBNB is spent. The new baseline is kept, so a permanently higher price does not block buybacks forever.
6. Spend = `min(reservoir * 25%, 2 WBNB)`. If spend < 0.05 WBNB, the call returns without changing state, so it can be retried later in the same 30-minute window.
7. Output quote: after deducting the 0.25% pool fee, the engine holds back `maxSlippageBps` (1.5%) of the input as headroom for price impact, quotes TSEA at the 60-minute TWAP, and caps the result at 5,000,000 TSEA. `desiredOut = min(quoteOut, maxBuyPerEpoch)`. If `desiredOut == 0`, `settleEpoch()` returns without changing state, same as the below-minSpend retry.
8. `amountInMax = min(twapCost(desiredOut) + 1.5%, spend)`. The engine calls `SwapRouter.exactOutputSingle` with `amountOut = desiredOut`, `amountInMaximum = amountInMax`, `fee = 2500`, and `deadline = block.timestamp + 300`.
9. The engine checks that it received exactly `desiredOut` TSEA and spent no more than `amountInMax` and `spend`.
10. The engine burns the TSEA it received, then calls `FounderPool.onProtocolBurn(received, supplyBefore)` where `supplyBefore` is `TSEA.totalSupply()` before the engine's burn.
11. `lastFinalizedEpoch` is updated on every terminal outcome: an expired epoch (step 3), a breaker skip (step 5), or a successful buy (step 10). `lastTseaTick` and `lastTwapSet` change only on a buy or a breaker skip; expired epochs, below-minSpend no-ops, and reverts leave the TWAP baseline untouched. A revert anywhere leaves state unchanged so the call can be retried while the window is open.
12. **Spot-push fail-closed (known limitation, founder-accepted residual Medium, 1 Jan 2027):** if a spot-price push moves the executable price beyond the settlement slippage tolerance (about 1.25% / 0.73% at the caps), `exactOutputSingle` reverts (the router will not fill `desiredOut` within `amountInMax` / the spend cap), so the epoch fails closed: no buy, no partial fill, no fallback route; after the 30-minute window the epoch expires without a buy and the WBNB reservoir stays in the engine. This is accepted for independent auditor review, not fixed, and not a security guarantee.

The holdback in step 7 means the WBNB actually used is slightly below the 25% ceiling: roughly `reservoir × 25% × 99.75% × 98.5%` when the 25% rule and not the 2 WBNB cap binds. This was added after a BSC fork run showed that quoting the full post-fee amount for `exactOutputSingle` made the real pool demand slightly more WBNB than `spend` because of price impact.

## FounderPool and FounderLock (S5-flex)

`FounderPool` holds 40,000,000 TSEA (4% of supply) and tracks `redeemRemaining` (T), `redeemExercised`, and `commitmentUnvested` (K). Its TSEA balance must equal `T + K` (donations aside). Both buckets are plain TSEA with no voting rights or special class; the only restrictions are in these two contracts.

### Redeem (5,000,000 TSEA): months 13..60, cumulative carry-forward

- Only the `founder` address can call `exerciseRedeem(amount)` with `msg.value = amount * strikePerTokenWei / 1e18` (floored; exact value required or `BadValue`). The strike is fixed at deployment. At the launch strike `108,751,725,172`, any `amount <= 9,195,256` wei of TSEA floors the cost to 0, so a founder-only call can succeed with `msg.value == 0`. Eligibility still caps cumulative exercise. Founder decision for PR #15: this is accepted Known Risk F01, stays in the frozen code with no code change, and is flagged for the external auditor to review. Impact bound: at most `9,195,256` wei of TSEA per call, founder-only.
- `m = min(floor((now - launchTime) / 30 days), 120)` is the full 30-day month since launch.
- **Exercise window:** full months 13..60 inclusive. From month 61 (`m > 60`) `exerciseRedeem` reverts `WindowClosed`. In months 0..12 any positive exercise reverts `OverQuota` because cumulative eligibility is 0 through month 12.
- **Cumulative eligibility** (`redeemEligibility(m)`):
  - `0` for `m <= 12`;
  - `floor(5,000,000e18 * (m - 12) / 48)` for months 13..59 (1/48 of 5,000,000 = 104,166.666666666666666666 TSEA per month added to a cumulative line);
  - `5,000,000e18` for `m >= 60`.
- **Carry-forward:** there is no mandatory monthly batch and no monthly cap snapshot. Unused allowance simply carries forward, so `redeemExercised + amount <= redeemEligibility(m)` and `amount <= redeemRemaining`, else `OverQuota`. The founder can skip months and later exercise the accumulated allowance: up to 12/48 = 1,250,000 TSEA at month 24, 24/48 = 2,500,000 at month 36, 47/48 at month 59, and the full 5,000,000 at month 60.
- **Cost:** at the $458 deployment strike (`108,751,725,172` wei per TSEA), exercising the full 5,000,000 Redeem costs `5,000,000e18 * 108,751,725,172 / 1e18 = 543,758,625,860,000,000` wei = **0.54375862586 BNB**.
- **Expiry:** `burnExpiredRedeem()` is permissionless and calls `sync()` first. It requires `month() > 60` (month 61 or later; `NotExpired` while `m <= 60`, so month 60 is never auto-burned and remains fully usable by the founder). It burns all `redeemRemaining`, sets it to zero, and emits `ExpiredRedeemBurned`. It never burns Commitment. If the founder never exercises, the whole 5,000,000 Redeem becomes burnable from month 61; if the founder exercises everything by month 60, nothing remains to burn.
- BNB paid is wrapped to WBNB, sent to `FeeRouter`, and routed (90% reservoir, 5% ops, 3% bounty, 2% community). Exercised TSEA goes to `FounderLock`, which records a tranche at that month.

### Commitment (35,000,000 TSEA): 36-month cliff, tranches 37..96 (S5)

- Nothing vests through month 36: `lastVestMonth` starts at 36 and `claimableCommitment()` is zero through month 36.
- `sync()` is permissionless and idempotent. For each matured month `j` from `lastVestMonth + 1` to `target = min(m, 96)`, the tranche `K / (97 - j)` (K = unvested before that month) moves to `FounderLock` and `commitmentUnvested` decreases. Month 37 moves the first tranche `35,000,000 / 60 = 583,333.333333333333333333` TSEA, leaving `34,416,666.666666666666666667` unvested; by month 60, 24 tranches have moved `13,999,999.999999999999999992` TSEA (14,000,000 less 8 wei of floor dust). The final tranche at month 96 takes all remaining K, so `commitmentUnvested == 0` after the month-96 sync and `lastVestMonth` stops at 96. Later syncs are no-ops.
- If a BP1 haircut reduces K during vesting, later tranches are computed from the reduced K, so the sum of tranches equals the Commitment that survived BP1.
- `sync()` runs at the start of `onProtocolBurn`, `exerciseRedeem`, `burnExpiredRedeem`, and `FounderLock.claimCommitment`.

### FounderLock

- **Redeem per-exercise tranches:** every `notifyRedeem(amount)` from `FounderPool` records a `(amount, e)` tranche at the lock's current `month()` `e` (capped at 120). Multiple exercises in the same month merge into one tranche entry. Distinct tranches are bounded by `MAX_REDEEM_TRANCHES = 48` (one per exercise month 13..60); a 49th distinct month reverts `TooManyTranches`.
- For each tranche, elapsed months are `k = month() - e` (0 if negative; `month()` is capped at 120) and the unlock numerator is `V(k) = 0` for `k <= 12`, `k - 12` for `k = 13..59`, and `48` (100%) for `k >= 60`. Entitlement is the sum over tranches of `floor(amount * V(k) / 48)`; `claimableRedeem = redeemEntitlement - redeemReleased`.
- **Redeem vesting boundaries:** cliff 12 months + linear 48 months from each exercise month. Exercise at month 13: zero through month 25, first non-zero at month 26 (`k = 13`, 1/48), full at month 73 (`k = 60`). Exercise at month 60: zero through month 72, first non-zero at month 73, full at month 120. The maximum horizon is therefore month 120 (exercise in the last month 60), which is why `MAX_MONTHS` stays 120.
- Only the founder can claim Redeem, and only for tokens already exercised into the lock.
- **Commitment:** `claimableCommitment()` is zero while `month() <= 36`; from month 37 it returns `commitmentVested - commitmentClaimed`. The first claimable month is 37 (matching the first pool tranche), and everything vested is claimable through month 96. `claimCommitment()` calls `FounderPool.sync()` first and then pays the founder.
- Only `FounderPool` can call `notifyRedeem` / `notifyCommitment`; only the founder can call `claimRedeem` / `claimCommitment`.

### BP1: pro-rata founder burn

When the engine burns `B` TSEA bought on the market, `FounderPool` also burns its pro-rata share so the founder buckets do not grow as a share of supply:

```
x  = P * B / (S - P)          (capped at P)
xT = x * T / P
xK = x - xT
```

`S` is `totalSupply()` before the engine burn, `P = T + K` after `sync()`. `x` is burned from the FounderPool balance and split pro-rata between Redeem and Commitment. Tokens already in `FounderLock` are never touched. A voluntary `TSEA.burn` by any holder does not trigger BP1.

The "4%" founder share (0.5% Redeem + 3.5% Commitment = 40,000,000 TSEA) is therefore an initial ceiling, not a fixed percentage forever. At each engine buyback BP1 preserves the pool ratio `P / S`; everything else moves it. Commitment vesting and Redeem exercises move tokens out of the FounderPool into `FounderLock` (`P` falls while `S` is unchanged), so the pool ratio falls. TSEA-side fee burns and voluntary burns shrink `S` without changing `P`, so the pool ratio rises. An engine buyback burns `B` from the market and `x` from the pool in the same settlement, leaving `P / S` where BP1 set it; tokens already in `FounderLock` are never haircuted, so their share of supply rises as supply shrinks. The 4% ceiling is not re-imposed between events. Once Redeem or Commitment tokens reach `FounderLock`, they are outside `P` and immune to later BP1 haircuts. `burnExpiredRedeem()` reduces T (and `P`) without changing S, which also lowers `P / S`.

Example (S5-flex, month 37, no exercise; exact wei math as asserted in `test_OnProtocolBurnS5FlexExampleExactly`, which uses a freshly minted `S = 1,000,000,000` with no Bootstrap dust burn): `S = 1,000,000,000`, `P = 39,416,666.666666666666666667` (`T = 5,000,000`; `K = 34,416,666.666666666666666667` after the first Commitment tranche of `583,333.333333333333333333` at month 37), `B = 5,000,000`. A live post-deploy `S` is 1,000,000,000 minus the wei dust Bootstrap burned, so the same formula applies with that smaller `S`:

| Result | TSEA |
|---|---:|
| `x` | 205,170.469332870651513837 |
| `xT` | 26,025.852346664353257569 |
| `xK` | 179,144.616986206298256268 |
| Pool after (`P - x`) | 39,211,496.197333796015152830 |
| Supply after (`S - B - x`) | 994,794,829.530667129348486163 |

This exact example is asserted in `test_OnProtocolBurnS5FlexExampleExactly`. After month 96, K is zero and BP1 applies only to any Redeem still held by `FounderPool`; after an expiry burn only unvested K remains in `P`, so BP1 applies only to K; if `P == 0` the call is a no-op.

## Ops, bounty, and community vaults

The 10% non-burn share of WBNB fees is split across three separate 2-of-3 Safe multisigs (ops, bounty, community). Before Gate 0 closes, each Safe must have the founder plus two independent signers, and all addresses must be published.

- **Contributor pay (spec v1.5 E2):** from Gate 1 onward, contributor pay including the founder is capped at 40% of the OpsVault WBNB balance measured at the start of the calendar month (excluding E4 Tide POL funds), requires an invoice plus approval from another signer (co-signer), and is paid in WBNB/stablecoins (not TSEA) so the founder can earn without selling tokens. Founder approval can never be the sole approval for the founder's own payment; every payment is logged publicly.
- **Tide POL (spec v1.5 E4):** Protocol-Owned Liquidity runs via the OpsVault after launch/Gate 1, with up to 20% of monthly WBNB inflow allocated: half of the WBNB buys TSEA on the open market, and the TSEA bought plus the other half of the WBNB are paired into a wide-range PancakeSwap v3 TSEA/WBNB LP position held by the OpsVault Safe (not `FeeVault`, whose LP is untouched). No POL buy may be executed within 60 minutes before a BurnEngine epoch boundary. Monthly cap, public transaction records, and disclosure of impermanent-loss risk apply; audit/bounty/community funds are never used. POL adds WBNB bid depth and market-buys TSEA; it is not a price floor and does not restrict trading.

## What is not promised

There is no presale or public sale, and the project does not promise a listing, price support, return, yield, or buyback. TSEA is a meme coin with no intrinsic value and no expectation of financial return; it is not audited, ZK-based, or post-quantum-ready. The Tide Engine can skip epochs (circuit breaker, expired window, low reservoir, oracle not ready), and fees depend on trading activity.
