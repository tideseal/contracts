# Threat Model and Known Limitations

**Status:** pre-launch Gate 0; internal working document for reviewers. Not an independent audit; no security guarantee. This supplements [SECURITY.md](SECURITY.md) and [AUDIT-SCOPE.md](AUDIT-SCOPE.md).

## Assets and trust boundaries

| Asset / function | Custodian / control | Primary risks |
|---|---|---|
| 960M TSEA single-sided LP position | `FeeVault` (collect-only; immutable `tokenId`); LP NFT cannot be moved | Pool price manipulation, LP range/exhaustion, fee-generation liveness, oracle manipulation |
| Fee flow (WBNB and TSEA fees) | `FeeVault` → `FeeRouter` (immutable split) | Reentrancy, arbitrary calls, accounting/dust errors |
| BurnEngine WBNB reservoir | `BurnEngine` (ownerless) | TWAP manipulation, swap failure/DoS, slippage, MEV, spend/output cap interaction |
| Founder pool 40M (5M Redeem + 35M Commitment) | `FounderPool` / `FounderLock`; immutable founder EOA | BP1 accounting, vesting/expiry boundaries, key loss/compromise, reentrancy, rounding |
| One-shot deployment | `Bootstrap` (immutable deployer) + `BurnEngineDeployer` | Front-running/address griefing, misconfiguration, wrong router/pair, residual approvals/dust |
| Off-chain Safe vaults | 3 separate Safe contracts (threshold 2 planned + Founder Guard) | Signer collusion, owner rotation, key loss, policy ambiguity (E2/E4 are off-chain) |

## Actors

- **Permissionless users/keepers:** anyone can call `FeeVault.collect`, `FeeRouter.route`, `BurnEngine.settleEpoch`, `FounderPool.sync`/`burnExpiredRedeem`, `increaseObservationCardinalityNext`; none can choose arbitrary recipients or amounts.
- **Founder:** only caller for `exerciseRedeem`, `claimRedeem`, `claimCommitment`; controls immutable founder EOA. Cannot mint, pause, upgrade, move LP, or change fee flow.
- **BurnEngine:** only caller for `FounderPool.onProtocolBurn`; only `FounderPool` can call `FounderLock.notify*`.
- **External protocols:** Pancake v3 factory/pool/NPM/SwapRouter, WBNB/WETH9; assumed canonical and live. Wrong router is rejected by deploy script config; SmartRouter is explicitly rejected.
- **Off-chain Safes/signers:** control only their own WBNB vault balances; no power over core contracts.

## Invariants checked (see tests and `docs/SECURITY.md`)

1. TSEA total supply only decreases; `burn` is self-burn only; no mint/owner path.
2. FeeVault cannot transfer/approve the LP NFT, change liquidity, or call arbitrary targets; collect goes only to FeeRouter.
3. FeeRouter TSEA balance burns 100%; WBNB floors 5/3/2% with remainder (dust) to BurnEngine; zero balance no-op.
4. BurnEngine `spent <= amountInMax <= spend`, `received == desiredOut`, spend ≤25% reservoir and ≤2 WBNB, output ≤5M TSEA; epoch finality monotonic; no leftover TSEA in engine after successful settlement.
5. FounderPool `TSEA.balanceOf(pool) == redeemRemaining + commitmentUnvested` (excluding unsolicited donations); FounderLock ledger equals balance (excluding donations); BP1 updates only FounderPool T/K, never FounderLock.
6. Redeem eligibility/exercise window/expiry/tranche vesting bounds; Commitment cliff/tranches/claims; no over-release/double-claim.
7. Bootstrap one-shot: immutable deployer, `done` set before external calls; predicted CREATE addresses; exact tick/sqrtPrice/boundary guards; LP mint to predicted FeeVault; dust burned; no admin selectors.
8. TWAP is clamped to `[tickLower, tickUpper]` before normalization, breaker, quote, baseline and events; `_quoteAtTick` handles high-ratio branch (ticks ≥443637) without overflow; breaker skip precedence over `minSpend`.

## Key threat scenarios and mitigations

| Scenario | Mitigation / status |
|---|---|
| Zero-input pool swap walks boundary tick to extreme and poisons TWAP | **Fixed** (deep audit): clamp raw meanTick to LP range before pricing/breaker/baseline; unit tests both orientations; keeper mirrors clamp. Residual extremes outside LP range still clamp; accepted spot-push below. |
| Spot price pushed above TWAP so exact-output swap reverts (`Too much requested`) and epoch expires | **Accepted known limitation** (founder 1 Jan 2027): tolerance ~1.25% (2 WBNB cap) / ~0.73% (25% rule); attacker can hold spot through 30-min grace; epoch expires, reservoir kept, no loss. No partial fill/fallback; independent auditor to assess. |
| Upward TWAP manipulation within 487-tick breaker | Bounded by breaker (rise >487 = skip, baseline updates), spend caps, output cap and 1.5% headroom; positive-EV manipulation bounded by 2 WBNB spend cap; documented limitation. |
| Single-sided LP price falls to launch tick / no bid | Active range starts at launch FDV $50k (token0 tickLower) or tickUpper (token1); below launch no WBNB bid, fee generation stops; no floor claim. LP cannot be withdrawn. |
| LP exhausted above upper range | Active range upper ≈$10B: at top all 960M TSEA is in pool as WBNB only; above range no TSEA liquidity; DEX-only founder exit is capped by pool WBNB (~$21.4M at $10B) and cannot realize blue-chip marks; external liquidity needed. |
| Pre-created pool blocks Bootstrap.deploy | Bootstrap checks exact tick + sqrtPrice and reverts atomically on mismatch; deploy script preflights `Factory.getPool == 0` before broadcast; broadcast is 3 sequential txs. A front-run between tx 2 and tx 3 can initialize the predicted TSEA/WBNB/2500 pool at the wrong tick; tx 3 then reverts `PoolTickMismatch` and rolls back, and that predicted TSEA address stays poisoned, so recovery is a new nonce. Use a private/MEV-protected RPC. Open PR #11 recorded a local-fork rehearsal of this case; Gate 0 still needs a dry run with the intended deployer and published Safes. |
| Wrong SwapRouter / NPM / WBNB config | Deploy script pins canonical BSC addresses and rejects SmartRouter; `validateConfig` checks exact sqrt/strike/range; Bootstrap/BurnEngine check code and pair/fee; no admin rescue if misconfigured. |
| Founder EOA key loss / compromise | Founder address immutable in FounderPool/Lock; key loss locks founder pool (no recovery role/timelock; Seed backup + hardware wallet required). Safe vaults planned founder-required guard; no recovery timelock (founder loss freezes vaults). |
| Two independent signers collude | Planned Safe Guard founder-required blocks tx/owner changes without founder signature; founder still needs at least one independent signer. Guard contract not yet built/audited. |
| BP1 / FounderPool accounting | `sync()` before haircut; `x <= P`, `xT<=T`, `xK<=K`; invitations: unsolicited donations are ignored surplus (not ledger); tested/invariants. |
| Rounding/dust | Floor divisions favor protocol/documented dust; 5M TSEA output cap can bind before 25% rule leaving WBNB idle; docs disclose actual-spend caveat. Bootstrap burns single-sided LP mint dust (`<= 1e6` wei; open PR #11 observed 888 wei). |
| Redeem cost floors to zero for dust amounts | **Accepted Known Risk F01** (founder decision for PR #15; Low; no code change). At launch strike `108,751,725,172`, each founder-only `exerciseRedeem` call can take at most `9,195,256` wei of TSEA at `msg.value == 0`. Eligibility still caps the total. Frozen code stays unchanged. Flagged for the external auditor to review. |
| Unsolicited transfers/donations | Donations to FounderPool/FounderLock are surplus and not credited; TSEA/WBNB/BNB stuck by design (no rescue). Forced BNB on FounderPool (`selfdestruct` / coinbase) has no rescue path. |
| `BurnEngineDeployer.used` has no event | Informational. `used()` remains readable. Later audit scope if indexers need an event. |
| Oracle cardinality insufficient/OLD | BurnEngine fails closed until 60-min history exists; cardinality grown post-deploy in 32×500-slot chunks (permissionless keeper); 16,000 observations cover ~2–3.3 hours at 0.45–0.75s blocks; if block time falls below ~0.4s ring could be shorter than 60m (fail-closed until raised). |
| MEV/sandwich on buyback | TWAP window at epoch boundary, `maxSettleDelay`, `effectiveIn` headroom, private RPC recommended; not MEV-proof. |
| Off-chain E2/E4 policy breach | E2 40% start-of-month OpsVault WBNB balance excluding E4 POL; E4 ≤20% monthly inflow, no POL buy 60min before epoch boundary; both are Safe policies, not contract-enforced; monthly public reporting. |
| Immutable bug after deploy | No pause/upgrade/admin; only disclosure/monitoring/documentation. Gate 0 requires independent audit before deploy. |

## Out of scope / assumptions

- OZ ERC20/ERC721, Pancake v3 core/periphery, WBNB WETH9, Chainlink/VRF/Brevis (not used), Safe contracts themselves (planned Safe Guard must be audited separately).
- E2/E4 policy enforcement, signer legal agreements, KYC, tax/legal characterization (counsel separate).
- Rust off-chain tooling is reviewed separately and is not a substitute for contract audit; keeper liveness is permissionless (anyone can settle), but operator RPC/key handling is out of scope.
- Price/return/listing promises are out of scope by design; no scheme can guarantee blue-chip status or liquidity.

## Residual / open before Gate 0

1. Independent human audit (zero budget; free form applications prepared, not submitted).
2. Safe Guard founder-required contract design/build/audit before Safe creation.
3. Fork/testnet **deploy rehearsal** of `script/Deploy.s.sol` (both orientations, canonical contracts, preflight + verify) with the intended deployer and published Safes. Open PR #11 recorded a local-fork rehearsal with placeholder accounts; that does not close Gate 0.
4. Optional deterministic combo test for exercise→BP1→expiry→claim and a real-pool token1 verify test.
5. Final audit commit freeze; deployment commit must equal audit commit.
6. External auditor review of accepted Known Risk F01: founder-only Redeem dust rounding, at most `9,195,256` wei of TSEA per call at `msg.value == 0` under the launch strike. Frozen code is unchanged.

## Reporting

See [SECURITY.md](SECURITY.md); do not publish exploit details before coordinated disclosure. This document is a working threat model, not a guarantee or independent audit.
