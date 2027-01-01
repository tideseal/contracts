# Multisig inventory and registry

> Status: **not audited, not deployed**. Every Safe address, Guard address, and signer address below is **TBD**. Do not treat this template as a live ownership map. Publish checksummed addresses here before deployment, after [issue #7](https://github.com/tideseal/contracts/issues/7) closes.

Framework: [Planning & Classification](https://frameworks.securityalliance.org/multisig-for-protocols/planning-and-classification/), [Registration & Documentation](https://frameworks.securityalliance.org/multisig-for-protocols/registration-and-documentation/).

Update this file after every owner, threshold, Guard, or classification change. Keep it matched to on-chain state.

## Access-control inventory (privileged roles)

Core contracts have no owner. The vaults cannot change `TSEA`, `FeeVault`, `FeeRouter`, `BurnEngine`, `FounderPool`, or `FounderLock`.

| Role | Held by | Contract | Capabilities | Constraints | Blast radius if compromised |
|---|---|---|---|---|---|
| Deployer (one-shot) | Deployer EOA, TBD | `Bootstrap` | Call `deploy` once | Immutable; useless after `done` | Wrong config if used before deploy; none after |
| Founder EOA | Founder, TBD | `FounderPool`, `FounderLock` | `exerciseRedeem`, `claimRedeem`, `claimCommitment` | Schedule and strike immutable | Founder tokens only; no mint/pause |
| OpsVault owners | Safe, address TBD | OpsVault Safe | Move OpsVault assets; E2/E4 off-chain | Threshold 2; founder signature required after Guard install; no core-protocol power | OpsVault balance and any POL the Safe holds |
| BountyVault owners | Safe, address TBD | BountyVault Safe | Move BountyVault assets | Same Safe policy | BountyVault balance |
| CommunityVault owners | Safe, address TBD | CommunityVault Safe | Move CommunityVault assets | Same Safe policy | CommunityVault balance |
| Keeper | Low-balance hot key, TBD | none | Permissionless `settleEpoch` / oracle growth | No privileges | Gas balance only |

## Classification (draft, to confirm before Safe creation)

These vaults do not control protocol upgrades. They hold fee-share WBNB. Impact starts low and rises with vault balances. SEAL's example treasury thresholds (3-of-5, 4-of-7) are higher than the decided threshold 2. Compensating controls in the decided model: three separate Safes, founder-required Guard, hardware wallets, independent signers, and published addresses. Residual: no timelock, immediate execution, founder key is a liveness single point.

| Vault | Impact (initial) | Operational | Threshold | Timelock |
|---|---|---|---|---|
| OpsVault | Low at launch; revisit if balance grows | Routine (E2/E4 monthly) | 2 | None (founder decision) |
| BountyVault | Low at launch | Routine | 2 | None |
| CommunityVault | Low at launch | Routine | 2 | None |

Reclassify if a vault's direct exposure or operational tempo changes.

## Registry template

Copy one block per Safe. Leave **TBD** until the value is real.

### OpsVault

```text
Multisig Name: TIDESEAL OpsVault
Address: TBD
Network: BNB Smart Chain (chain ID 56)
Safe version: 1.5.0 SafeL2 (confirm before creation)
Threshold: 2
Owners: founder + 2 to 4 independent signers (owner count TBD)
Guard: FounderGuard TBD (PR #10; not audited; not deployed)
Classification: Low / Routine (draft)
Purpose: Receive 5% of WBNB fees; E2 contributor pay; E4 Tide POL after Gate 1
Related: FeeRouter opsVault immutable, set at protocol deployment

Signers:
- Founder: TBD — verification signature: TBD
- Independent 1: TBD — verification signature: TBD
- Independent 2: TBD — verification signature: TBD
- Independent 3 (optional): TBD
- Independent 4 (optional): TBD — requires Guard owner-count change (PR #10 currently max 4 owners)

Delegated proposer (non-owner): TBD
Timelock: none
Last updated: TBD
Updated by: TBD
```

### BountyVault

```text
Multisig Name: TIDESEAL BountyVault
Address: TBD
Network: BNB Smart Chain (chain ID 56)
Safe version: 1.5.0 SafeL2 (confirm before creation)
Threshold: 2
Owners: founder + 2 to 4 independent signers (owner count TBD)
Guard: FounderGuard TBD (PR #10; not audited; not deployed)
Classification: Low / Routine (draft)
Purpose: Receive 3% of WBNB fees; planned bounty payouts after a verified fix
Related: FeeRouter bountyVault immutable, set at protocol deployment

Signers:
- Founder: TBD — verification signature: TBD
- Independent 1: TBD — verification signature: TBD
- Independent 2: TBD — verification signature: TBD
- Independent 3 (optional): TBD
- Independent 4 (optional): TBD — requires Guard owner-count change

Delegated proposer (non-owner): TBD
Timelock: none
Last updated: TBD
Updated by: TBD
```

### CommunityVault

```text
Multisig Name: TIDESEAL CommunityVault
Address: TBD
Network: BNB Smart Chain (chain ID 56)
Safe version: 1.5.0 SafeL2 (confirm before creation)
Threshold: 2
Owners: founder + 2 to 4 independent signers (owner count TBD)
Guard: FounderGuard TBD (PR #10; not audited; not deployed)
Classification: Low / Routine (draft)
Purpose: Receive 2% of WBNB fees; community allocations under published policy
Related: FeeRouter communityVault immutable, set at protocol deployment

Signers:
- Founder: TBD — verification signature: TBD
- Independent 1: TBD — verification signature: TBD
- Independent 2: TBD — verification signature: TBD
- Independent 3 (optional): TBD
- Independent 4 (optional): TBD — requires Guard owner-count change

Delegated proposer (non-owner): TBD
Timelock: none
Last updated: TBD
Updated by: TBD
```

## Shared configuration (when known)

| Item | Value |
|---|---|
| FounderGuard address | TBD |
| SafeL2 1.5.0 singleton | `0xEdd160fEBBD92E350D4D398fb636302fccd67C7e` (from PR #10 notes; confirm at creation) |
| CompatibilityFallbackHandler 1.5.0 | `0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4` |
| MultiSendCallOnly 1.5.0 | `0xA83c336B20401Af773B6219BA5027174338D1836` |
| Primary channel | TBD |
| Backup channel | TBD |
| Security contact | GitHub private vulnerability reporting on `tideseal/contracts` |

## Signer-update log

```text
Multisig Name:
Address: TBD
Network: BNB Smart Chain
Updated by:
Update Date:

Threshold: 2 (unchanged unless founder revisits the decided model)

Signer Changes:
Additions:
- [Handle]: [Address] - [Verification signature]
Removals:
- [Handle]: [Address]

Current Signer Set:
- Founder: [Address]
- ...

Transaction: [explorer link]
```

## Attestation

This inventory **deviates** from SEAL defaults that recommend a timelock, higher treasury thresholds, and an allowance-module rescue path. Justification: core contracts are immutable and not owned by these Safes; the founder chose threshold 2, a founder-required Guard, and no recovery timelock. Compensating controls are listed in [SEAL-GAP-ANALYSIS.md](SEAL-GAP-ANALYSIS.md). Safes are not created yet.
