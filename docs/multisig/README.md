# Multisig operations

> Status: **not audited, not deployed**. No Safe exists yet. Signer recruitment is open ([issue #7](https://github.com/tideseal/contracts/issues/7)). Addresses in these documents are **TBD**. This is operational documentation, not an independent audit and not a claim that any vault is live.

TIDESEAL core contracts have no owner, pause, or upgrade path. The only off-chain privileged roles are three Safe vaults that receive fixed WBNB fee shares:

| Vault | Fee share | Purpose |
|---|---|---|
| OpsVault | 5% | Operations, E2 contributor pay, E4 Tide POL (off-chain policies) |
| BountyVault | 3% | Planned bounty payouts after a fix is verified |
| CommunityVault | 2% | Community allocations under published policy |

## Decided signer model

Each Safe is owned by **the founder plus 2 to 4 independent signers**, with **threshold 2**. A Safe Guard ([PR #10](https://github.com/tideseal/contracts/pull/10), `FounderGuard` for Safe 1.5.0) requires the **founder's signature on every transaction**, including owner changes. There is **no recovery timelock**. Founder key loss freezes all three vaults.

That model is the source of truth. Older docs that said 2-of-3 are outdated.

The Guard in PR #10 is unaudited, unmerged, and currently locks owner count at 3..4 (founder plus 2 or 3 independent owners). Expanding to 4 independent signers (5 owners) needs a Guard change before Safe creation. See [SEAL-GAP-ANALYSIS.md](SEAL-GAP-ANALYSIS.md).

## Documents

| Document | What is inside |
|---|---|
| [SEAL-GAP-ANALYSIS.md](SEAL-GAP-ANALYSIS.md) | SEAL Multisig for Protocols checklist mapped to TIDESEAL (Met / Partial / Gap / N/A) |
| [SIGNER-ONBOARDING.md](SIGNER-ONBOARDING.md) | Hardware wallet, dedicated device, key hygiene, independence criteria, joining proof |
| [TX-VERIFICATION.md](TX-VERIFICATION.md) | Safe tx-hash verification on the hardware wallet, calldata decoding, second-signer review |
| [INVENTORY.md](INVENTORY.md) | Multisig registry template; addresses TBD until Safes exist |
| [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md) | Channels, incident response, signer rotation, founder-unavailability trade-offs |

## Framework

These procedures follow the SEAL Security Alliance [Multisig for Protocols](https://frameworks.securityalliance.org/multisig-for-protocols/overview/) framework and the related Wallet Security pages for hardware wallets, seed phrases, and Safe verification.

Related project docs: [SECURITY.md](../SECURITY.md) · [DEPLOYMENT.md](../DEPLOYMENT.md) · [THREAT-MODEL.md](../THREAT-MODEL.md) · [FAQ.md](../FAQ.md)
