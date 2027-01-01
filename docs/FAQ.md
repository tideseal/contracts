# FAQ

**Is TIDESEAL audited?**
No. Gate 0 is open. We have internal tests, fuzzing/invariants, Slither analysis, an internal spec-to-code review, and a six-lane deep internal audit — none of that is an independent audit. We do not use the word "audited" until an independent reviewer produces a report and fix review.

**Is TSEA deployed? Is there a presale or token sale?**
No. No TSEA token exists yet, there is no presale, no public sale, no airdrop, no token reserve, and no sell tax. Any address or "sale" claiming otherwise is not ours.

**What is TIDESEAL?**
An open-source, ownerless tokenomics reference project on BNB Chain: fixed-supply token, collect-only LP vault, immutable fee router, deterministic weekly TWAP buyback-and-burn engine, founder alignment pool, one-shot deployer, and Rust tooling/Tide Report. $TSEA is an experimental community asset with no intrinsic value and no promised utility.

**Why is the token supply fixed at 1,000,000,000?**
`TSEA` mints exactly 1,000,000,000 once. There is no mint function, owner, or upgrade path. After the single-sided LP mint, `Bootstrap` burns leftover wei dust, so post-deploy `totalSupply()` is 1,000,000,000 minus that dust (verify bound `<= 1e6` wei; the local-fork rehearsal in open PR #11 observed 888 wei). Supply can only decrease further through burns (`burn(uint256)` self-burn, FeeRouter TSEA-fee burn, BurnEngine buyback burn, BP1 founder-pool burn, expired Redeem burn).

**Where does the supply go?**
96% (960,000,000 TSEA) is intended as single-sided liquidity in a PancakeSwap v3 TSEA/WBNB pool at the 0.25% fee tier; the LP NFT is held by `FeeVault` and cannot be withdrawn. The pool receives 960,000,000 minus the same wei dust that Bootstrap burns. 4% (40,000,000 TSEA) is the founder pool: 0.5% Redeem (5,000,000) + 3.5% Commitment (35,000,000). There is no other allocation.

**What is the launch price and range?**
Target FDV $50,000 at the BNB $458 snapshot ($0.00005/TSEA; effective $49,808.29 after tick alignment; strike 108,751,725,172 wei/TSEA = 1.0875e-7 BNB/TSEA). The active LP upper range is ≈$10B FDV (token0 ticks −160350..−38250; token1 38250..160350). A single-sided position at the lower/upper boundary means there is no WBNB bid below launch; price can fall to the launch tick and fees stop.

**How do fees work?**
TSEA-side swap fees are 100% burned. WBNB-side swap fees split 90% to `BurnEngine` (weekly buyback and burn), 5% OpsVault, 3% BountyVault, 2% CommunityVault. The 10% non-burn share is measured on the WBNB side; the often-quoted ~5% balanced illustration only holds when both fee sides are roughly equal.

**How does BurnEngine decide the buyback?**
Once per 7-day epoch, within 30 minutes of the boundary, anyone can call `settleEpoch()`. It reads a 60-minute TWAP ending at the boundary and clamps it to the LP range, checks the 487-tick circuit breaker, spends at most 25% of its WBNB reservoir (capped at 2 WBNB, minimum 0.05 WBNB), buys TSEA with `exactOutputSingle`, caps output at 5,000,000 TSEA and headroom at 1.5%, burns what it bought, and calls BP1. If oracle history is insufficient or the swap fails, it fails closed (reservoir kept). A spot push above the TWAP can make an epoch expire without a buy — a documented known limitation.

**What is the founder pool schedule?**
Redeem (5M, 0.5%): founder-only, fixed strike; exercise window months 13–60, cumulative eligibility carries forward (no mandatory monthly payment); each exercise is a tranche with cliff 12 + linear 48 months from exercise; unexercised Redeem burnable from month 61. Commitment (35M, 3.5%): 36-month cliff, 60 monthly tranches months 37–96, claimable from month 37, full month 96. BP1 burns a pro-rata share of unexercised/unvested founder tokens when the engine burns TSEA; tokens already in FounderLock are not touched.

**What is BP1?**
When `BurnEngine` burns `B` TSEA, `FounderPool.onProtocolBurn` computes `x = P*B/(S-P)` and burns `x` from its own balance pro-rata across Redeem and Commitment; the pool ratio P/S is preserved at that event. It is not a promise that founder share stays fixed over time.

**Are there admin keys or upgrades?**
No. Core contracts have no owner, pause, upgrade, proxy, or rescue function. The founder can only exercise/claim founder tokens; anyone can call permissionless functions. The only off-chain actors are the three Safe vaults for their own fee shares (policies E2/E4 are off-chain).

**Is there a DAO or voting?**
No on-chain governance and no special founder class/veto. TSEA is a plain ERC-20. Optional non-binding off-chain signaling (1T=1V, excluding locked/pool/Safe/burn/zero addresses) may be considered after Gate 1 only.

**What is the Safe/vault setup?**
Planned: three separate Safe vaults (OpsVault 5%, BountyVault 3%, CommunityVault 2%), threshold 2, with a **Safe Guard founder-required** on every transaction including owner changes; founder + minimum 2 independent owners (may expand to 4); no recovery timelock (founder key loss freezes vaults). The Guard contract is not yet built/audited; no Safe exists yet.

**Is the code safe to use?**
It has not been independently audited. Do not put real funds at risk. Use the public tests, docs, and independent review process; Gate 0 blocks deployment.

**Can I contribute?**
Yes — tests, docs, Rust tooling, research, reviews. See the organization `CONTRIBUTING.md` and `SECURITY.md` (private disclosure for vulnerabilities). No token sale, presale, paid promotion, or price promises.

**Is this financial advice?**
No. $TSEA is an experimental community asset with no intrinsic value; nothing here promises a listing, price, utility, or return.
