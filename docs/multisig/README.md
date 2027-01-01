# Multisig operations

> Status: **not audited, not deployed**. No Safe exists yet. Signer recruitment is open ([issue #7](https://github.com/tideseal/contracts/issues/7)). Addresses in these documents are **TBD**. This is operational documentation, not an independent audit and not a claim that any vault is live.

TIDESEAL core contracts have no owner, pause, or upgrade path. The only off-chain privileged roles are three Safe vaults that receive fixed WBNB fee shares:

| Vault | Fee share | Purpose |
|---|---|---|
| OpsVault | 5% | Operations, E2 contributor pay, E4 Tide POL (off-chain policies) |
| BountyVault | 3% | Planned bounty payouts after a fix is verified |
| CommunityVault | 2% | Community allocations under published policy |

## Decided signer model

Each Safe has **3 to 5 owners** (**the founder plus 2 to 4 independent signers**), with **threshold at least 2** (higher allowed). A Safe Guard ([PR #10](https://github.com/tideseal/contracts/pull/10), `FounderGuard` for Safe 1.5.0) requires the **founder's signature on every transaction**, including owner changes. There is **no recovery timelock**. Founder key loss is a **Known Risk**: all three vaults freeze. That risk is to be decided before the next audit; there is no recovery code for now. See PR #10 `docs/SAFE-GUARD.md`.

That model is the source of truth. Older docs that said 2-of-3 are outdated.

Confirmed Safe setup: Safe 1.5.0 SafeL2, the official 1.5.0 CompatibilityFallbackHandler, delegatecall only to MultiSendCallOnly (a Safe upgrade requires removing the Guard first), and one shared Guard for all three vaults. PR #10 now enforces 3 to 5 owners (founder + 2 to 4 independent signers) and threshold >= 2 (and <= owner count). The Guard remains unaudited and unmerged. See [SEAL-GAP-ANALYSIS.md](SEAL-GAP-ANALYSIS.md).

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
