# TIDESEAL Contracts ($TSEA)

> **Status: work in progress â€” pre-build / pre-audit. Not deployed. No token exists yet.**
> Nothing in this repository is an offer, a solicitation, or financial advice. Do not send funds to any address claiming to be TIDESEAL before the official deployment record is published here.

Smart contracts for **TIDESEAL ($TSEA)** on BNB Smart Chain (BEP-20): a fixed-supply token with a collect-only LP fee vault, an immutable fee router, a deterministic TWAP buyback-and-burn engine, and a time-locked founder alignment pool.

## Planned contracts (spec v1.2)

| File | Role |
|---|---|
| `src/TSEA.sol` | BEP-20 token, fixed 1,000,000,000 supply, own `burn(uint256)`, no owner/mint/tax/proxy |
| `src/FeeVault.sol` | Holds the PancakeSwap v3 LP NFT (`tokenId` immutable); only `collect()` fees to FeeRouter |
| `src/FeeRouter.sol` | TSEA-side fees burned 100%; WBNB-side split 90% BurnEngine / 5% Ops / 3% Bounty / 2% Community |
| `src/BurnEngine.sol` | Deterministic epochs, WBNB reservoir, 60-min TWAP at epoch boundary + circuit breaker, `exactOutputSingle` buyback, burn |
| `src/FounderPool.sol` | 3% Redeem (founder-only allowlist, launch-price, 120-month window) + 2% Commitment (monthly vesting); BP1 pro-rata burn |
| `src/FounderLock.sol` | Vesting ledger for Redeem (launch-anchored cliff 12 + linear 48 months) and Commitment (claimable from month 24) |
| `src/Bootstrap.sol` | One-shot deployer (CREATE, no admin): deploys core contracts, initializes the pool, mints the LP position to the predicted FeeVault address |

## Key facts

- Supply: 1,000,000,000 TSEA Â· 95% single-sided LP Â· 3% Redeem Â· 2% Commitment
- Pool: PancakeSwap v3 TSEA/WBNB, fee tier 0.25%
- Initial FDV target: $500,000 (tick-rounded â‰¤ 0.5%) Â· LP range up to $250,000,000
- Fee flow: TSEA side 100% burn; WBNB side 90% BurnEngine / 5% OpsVault / 3% BountyVault / 2% CommunityVault
- No admin, no upgrade, no proxy, no presale, no public sale

## Build & test

Built on **Foundry** (v1.11.0, solc 0.8.30, OpenZeppelin 5.7.0). The repository ships a devcontainer so the heavy build/test can run in **GitHub Codespaces** (Ubuntu, 2-core is enough for unit tests; invariants run in CI).

```bash
forge build
forge test
forge fmt --check
```

> Mainnet keys never go into Codespaces. Deployment is only done after independent audit (Gate 0), from a hardware wallet, with the audited commit.

## Repository layout

```
src/        contracts
test/       unit, fuzz, invariant, fork tests
script/     deploy / setup / simulation scripts (Foundry)
docs/       tokenomics, security, audit scope, deployment record
.devcontainer/  Codespaces definition (Foundry 1.11.0 + Node 22)
.github/workflows/  CI
```

## Security

- Not audited yet. Do not claim "audited" until an audit report over the deployed commit is published.
- No private keys, seeds, or `.env` files in this repository.
- Third-party agent skills are kept in a private maintenance repo, never here.

## License

MIT â€” see `LICENSE`.
