# Architecture

**Status:** pre-launch Gate 0. Not independently audited, not deployed, no token exists. This document describes the intended v1.5 system; it is not an audit report.

## System map

```mermaid
flowchart TB
    subgraph Deploy["One-shot deployment"]
        D[Deployer EOA / hardware wallet] -->|1. deploy| B[Bootstrap]
        D -->|2. deploy| BD[BurnEngineDeployer]
        D -->|3. Bootstrap.deploy(cfg)| B
    end

    subgraph Core["Core contracts (ownerless after deploy)"]
        T[TSEA<br/>mint 1B; dust burned at deploy]
        FV[FeeVault<br/>collect-only LP custodian]
        FR[FeeRouter<br/>immutable 90/5/3/2 + TSEA burn]
        BE[BurnEngine<br/>Tide Engine]
        FP[FounderPool<br/>Redeem / Commitment / BP1]
        FL[FounderLock<br/>S5-flex tranches]
    end

    subgraph External["External"]
        P[PancakeSwap v3<br/>TSEA/WBNB pool fee 2500]
        NPM[Pancake v3 NPM]
        R[Pancake v3 SwapRouter]
        S[OpsVault / BountyVault / CommunityVault Safe vaults]
    end

    B -->|CREATE nonce 1| T
    B -->|CREATE nonce 2| FR
    B -->|CREATE nonce 3| FP
    B -->|CREATE nonce 4| FL
    B -->|helper CREATE| BE
    B -->|NPM.mint 960M TSEA -> predicted FeeVault| FV
    B -->|helper deployBurnEngine| BD
    FV -->|holds LP NFT| P
    FV -->|collect then route| FR
    FR -->|TSEA 100% burn| T
    FR -->|WBNB 90%| BE
    FR -->|WBNB 5% / 3% / 2%| S
    BE -->|observe TWAP + exactOutputSingle| P
    BE -->|exactOutputSingle| R
    BE -->|burn bought TSEA| T
    BE -->|onProtocolBurn B, S_before| FP
    FP -->|Commitment tranches m37..96| FL
    FL -->|claims| Founder[Founder EOA]
    FP -->|exercise Redeem m13..60| FL
```

## Contracts

| Contract | Role | Key invariants / limits |
|---|---|---|
| `TSEA` | Fixed-supply BEP-20; `burn(uint256)` self-burn only | No owner/mint/pause/blacklist/tax/proxy; mint is 1,000,000,000; Bootstrap burns LP-mint dust; total supply only decreases |
| `FeeVault` | Owns the single Pancake v3 LP NFT; `collect()` is permissionless and forwards fees to immutable `FeeRouter` | Immutable NPM/FeeRouter/tokenId; no NFT transfer/approval, no liquidity change, no arbitrary call |
| `FeeRouter` | Splits balances: TSEA 100% burned; WBNB 90% BurnEngine, 5% OpsVault, 3% BountyVault, 2% CommunityVault; dust to BurnEngine | Immutable recipients; permissionless `route()`; reentrancy lock |
| `BurnEngine` | Weekly TWAP buyback-and-burn; clamps TWAP to LP range; breaker; spend/output/slippage caps; burns and calls BP1 | No owner/admin; ownerless epoch state machine; fail-closed |
| `FounderPool` | Holds 40M founder allocation: 5M Redeem + 35M Commitment; S5-flex eligibility; BP1 haircuts unexercised/unvested T/K | Founder-only exercise; permissionless sync/expiry; BP1 only callable by BurnEngine |
| `FounderLock` | Records per-exercise Redeem tranches (max 48, same-month merge) and Commitment tranches; founder-only claims | Per-tranche cliff 12 + linear 48; Commitment claimable from month 37; no double claim |
| `Bootstrap` | One-shot deployer: creates TSEA, FeeRouter, FounderPool, FounderLock, BurnEngine via helper, pool, LP, FeeVault; seeds FounderPool; burns dust | Immutable deployer; `done` set before external calls; predicted CREATE addresses checked; exact tick/sqrtPrice guards |
| `BurnEngineDeployer` | One-shot helper that deploys BurnEngine at a predicted CREATE address to stay under EIP-170 | Immutable `controller`; `used` flag |
| `TickMath` | Minimal `getSqrtRatioAtTick` port for quoting/TWAP | GPL-2.0-or-later; used with GPL notice |

## Deployment sequence

The deterministic script is `script/Deploy.s.sol` with helper `script/DeployLib.sol`.

1. Deploy `Bootstrap` from deployer nonce `n`.
2. Deploy `BurnEngineDeployer(controller = Bootstrap)` from nonce `n+1`.
3. Call `Bootstrap.deploy(cfg)`. Inside this single transaction:
   - CREATE `TSEA` (nonce 1), `FeeRouter` (2), `FounderPool` (3), `FounderLock` (4);
   - create/initialize the Pancake v3 pool at `sqrtPriceX96`, verify `slot0.tick == expectedTick` and exact sqrt price;
   - call `BurnEngineDeployer.deployBurnEngine(...)` (helper nonce 1); verify predicted address;
   - mint 960,000,000 TSEA single-sided LP NFT with recipient = predicted `FeeVault`;
   - CREATE `FeeVault` (nonce 5) with immutable `tokenId`; verify NFT owner/pair/fee;
   - transfer 40,000,000 TSEA to `FounderPool` (5M Redeem + 35M Commitment); burn any TSEA dust in Bootstrap;
   - emit `TidesealDeployed`.
4. The script preflights canonical addresses, chain ID, exact config, `Factory.getPool == 0`, and predicted code; after broadcast it runs `verifyDeployment` and logs a JSON record.

**Caveat:** `forge script --broadcast` sends three sequential transactions, not an atomic bundle. Use a private/MEV-protected RPC. A pool created for the predicted TSEA/WBNB/2500 pair between tx 2 and tx 3 makes `Bootstrap.deploy` revert `PoolTickMismatch` / `PoolPriceMismatch` and roll back atomically; the predicted TSEA address is then poisoned by that pool, so recovery is a new deployer nonce and a new TSEA, not a retry of the same Bootstrap. `verify(...)` is an as-deployed-state check (valid before first swap/settle/founder state change).

## Fee flow

```mermaid
sequenceDiagram
    participant U as Trader
    participant P as Pancake v3 Pool
    participant FV as FeeVault
    participant FR as FeeRouter
    participant BE as BurnEngine
    participant T as TSEA
    participant S as Safe vaults
    U->>P: swap (0.25% pool fee; ~68% LP share)
    FV->>P: NPM.collect(tokenId, FeeRouter)
    FV->>FR: route()
    alt TSEA fees
        FR->>T: burn(balance)
    else WBNB fees
        FR->>BE: 90% WBNB
        FR->>S: 5% Ops / 3% Bounty / 2% Community
    end
```

The non-burn share is 10% of WBNB-side fees; the TSEA-side fee is burned 100%. In a buy-dominated regime, total fee value is mostly WBNB-side (non-burn up to 10%); the ~5% balanced illustration applies only when both sides are roughly equal.

## BurnEngine (Tide Engine) state machine

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> TooEarly: now < startTime + epoch
    Idle --> Nothing: k <= lastFinalizedEpoch
    Idle --> Expired: delta > maxSettleDelay (no buy, baseline unchanged)
    Idle --> BreakerCheck: observe fixed 60m window; clamp meanTick to [tickLower,tickUpper]
    BreakerCheck --> Skipped: lastTwapSet && tseaTick - last >= maxTwapRiseTicks + 1 (updates baseline)
    BreakerCheck --> SpendCheck: otherwise
    SpendCheck --> Idle: spend < minSpend (retry allowed within grace)
    SpendCheck --> Buying: spend = min(reservoir*25%, 2 WBNB)
    Buying --> Settled: exactOutputSingle succeeds; burn; BP1; update baseline
    Buying --> Revert: router/limit/oracle revert (state unchanged)
    Expired --> [*]
    Skipped --> [*]
    Settled --> [*]
```

Key parameters: epoch 7 days; TWAP window 3600s; max settle delay 1800s; `minSpend` 0.05 WBNB; `spendBps` 2500; `maxSpendPerEpoch` 2 WBNB; `maxBuyPerEpoch` 5,000,000 TSEA; `maxSlippageBps` 150; `maxTwapRiseTicks` 487; `deadlineWindow` 300s; `POOL_FEE` 2500.

Known accepted residual: a spot push above the 60-minute TWAP can make the exact-output swap revert (`amountInMax` headroom ~1.25% / ~0.73% at caps); the epoch then expires with no buy and reservoir kept. This is a documented limitation, not fixed; independent audit still required.

## Founder pool (S5-flex + 4%)

- **Redeem (5,000,000 TSEA; 0.5%)**: founder-only, fixed strike `108,751,725,172` wei per whole TSEA; 5M costs `0.54375862586 BNB`. Exercise window months 13–60 inclusive; cumulative eligibility `floor(5M * (m-12)/48)` for m13..59, full 5M at m≥60; carries forward, no monthly obligation. Each exercise records a tranche at its exercise month (same-month merge; max 48). Per-tranche vesting `V(k)=0` for k≤12, `k-12` for 13..59, 48 for k≥60 (k = months since exercise). Unexercised Redeem burnable from m61. Exercise at m60 → full at m120.
- **Commitment (35,000,000 TSEA; 3.5%)**: 36-month cliff; 60 monthly tranches at m37..96 (`K/(97-m)`); full at m96; claimable from m37; claim syncs pool first.
- **BP1**: `x = P*B/(S-P)` where `P = redeemRemaining + commitmentUnvested` after `sync()`, `B` = engine burned, `S` = supply before engine burn; split `xT = floor(x*T/P)`, `xK = x - xT` capped at K; FounderPool burns x; tokens already in FounderLock are never haircut.

## Trust boundaries

- **Immutable core:** no admin/owner/upgrade; deployer only can call one-shot Bootstrap, helper only once; after deploy nobody can change parameters, fees, or vaults.
- **Off-chain Safe vaults:** OpsVault/BountyVault/CommunityVault are separate Safe contracts receiving fixed WBNB shares; E2/E4 are Safe policies, not contract-enforced. Planned design: threshold 2 + Founder Guard founder-required, founder + minimum 2 (may expand up to 4) independent owners; no recovery timelock; Guard contract not yet built/audited.
- **Founder:** immutable EOA in FounderPool/FounderLock; claims directly without Safe or independent signers.
- **External:** Pancake v3 pool/NPM/SwapRouter, WBNB; oracle cardinality grown post-deploy by permissionless keeper.

## Related docs

- [TOKENOMICS](TOKENOMICS.md) · [SECURITY](SECURITY.md) · [THREAT MODEL](THREAT-MODEL.md) · [AUDIT SCOPE](AUDIT-SCOPE.md) · [DEPLOYMENT](DEPLOYMENT.md) · [FAQ](FAQ.md) · [DOCS CONSISTENCY](DOCS-CONSISTENCY-2027-01.md)
