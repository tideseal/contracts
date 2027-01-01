# SEAL multisig gap analysis

> Status: **not audited, not deployed**. Signer recruitment ([issue #7](https://github.com/tideseal/contracts/issues/7)) is open. No Safe exists. This analysis is a Gate 0 working document, not an independent audit and not a claim that vault operations are live.

Framework start: [Multisig for Protocols overview](https://frameworks.securityalliance.org/multisig-for-protocols/overview/).

Decided signer model: three Safes (OpsVault, BountyVault, CommunityVault), each with 3 to 5 owners (founder plus 2 to 4 independent signers), threshold at least 2 (higher allowed), founder signature required by the Safe Guard in [PR #10](https://github.com/tideseal/contracts/pull/10), no recovery timelock. Confirmed setup: Safe 1.5.0 SafeL2, official 1.5.0 CompatibilityFallbackHandler, delegatecall only to MultiSendCallOnly (Safe upgrades require removing the Guard first), one shared Guard for all three vaults.

Status key:

- **Met**: in place today
- **Partial**: decided or drafted, not operational
- **Gap**: not done
- **N/A**: does not apply to this design

Recruitment is unfinished, so most operational items are Gap.

## Counts

| Status | Count |
|---|---:|
| Met | 6 |
| Partial | 46 |
| Gap | 60 |
| N/A | 11 |
| **Total** | **123** |

The Implementation Checklist rows repeat some earlier section items so administrators and signers can read that page as a standalone list. Counts include every table row in this file.

## Key takeaways

Source: [Key Takeaways](https://frameworks.securityalliance.org/multisig-for-protocols/key-takeaways/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Timelocks and on-chain guards | Partial | Guard designed in [PR #10](https://github.com/tideseal/contracts/pull/10); founder decided no recovery timelock | Merge and independently review the Guard before Safe creation. Founder key loss with no recovery is a Known Risk; decide before the next audit. See PR #10 `docs/SAFE-GUARD.md`. |
| Separate multisigs by function | Partial | Three vaults planned in [TOKENOMICS.md](../TOKENOMICS.md); core has no admin | Create the three Safes after signers and Guard are ready. |
| Dedicated keys per multisig | Gap | No signers published | Require a distinct hardware-wallet address per Safe ([SIGNER-ONBOARDING.md](SIGNER-ONBOARDING.md)). |
| Access-control inventory | Partial | Core permissions in [SECURITY.md](../SECURITY.md); Safe inventory template in [INVENTORY.md](INVENTORY.md) | Fill addresses after Safe creation. |
| Constrain emergency powers | N/A | Core contracts have no pause or admin | No emergency bypass to constrain. |
| Monitor timelock queues | N/A | No timelock in the decided model | Revisit only if a timelock is added. |
| Never copy addresses from explorer history | Gap | No published address book | Publish Safe and signer addresses in the inventory; use that book for payments. |
| Watch for permissionless Safe additions | Gap | No Safe addresses yet | Bookmark published Safes; verify full addresses ([TX-VERIFICATION.md](TX-VERIFICATION.md)). |
| Verify calldata, not just hashes | Partial | Runbook drafted in [TX-VERIFICATION.md](TX-VERIFICATION.md) | Practice on a test Safe before funding. |
| Delegated proposer and non-signer execution | Gap | Not configured | Appoint a non-owner proposer; avoid sign-and-execute. |
| Hardware wallets, backup infrastructure, drills | Gap | Required in onboarding docs; not done | Recruit signers, then run backup-UI and channel drills. |

## Planning and classification

Source: [Planning & Classification](https://frameworks.securityalliance.org/multisig-for-protocols/planning-and-classification/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Purpose and scope of each vault | Met | [TOKENOMICS.md](../TOKENOMICS.md), [SECURITY.md](../SECURITY.md) | Keep published if E2/E4 wording changes. |
| Access-control inventory of privileged roles | Partial | [SECURITY.md](../SECURITY.md) table; [INVENTORY.md](INVENTORY.md) | Add live Safe addresses. |
| Constraints and recovery assessed | Partial | Known Risk recorded: founder key loss freezes vaults; no recovery code for now. See [THREAT-MODEL.md](../THREAT-MODEL.md), [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md), and PR #10 `docs/SAFE-GUARD.md` | Decide recovery before the next audit. |
| Stakeholders / independent signers identified | Gap | [Issue #7](https://github.com/tideseal/contracts/issues/7) open | Recruit 2 to 4 independent signers. |
| Impact assessment | Partial | Draft classification in [INVENTORY.md](INVENTORY.md) | Revisit if vault balances grow. |
| Operational assessment | Partial | Routine vault ops; no protocol pause | Confirm response windows with signers. |
| Classification recorded | Partial | Draft only | Founder signs off before Safe creation. |
| Threshold matched to classification | Partial | Founder decided threshold at least 2, higher allowed. SEAL treasury examples are still higher than that minimum. | Record the chosen threshold on the inventory when Safes are created. |

## Setup and configuration

Source: [Setup & Configuration](https://frameworks.securityalliance.org/multisig-for-protocols/setup-and-configuration/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Safes deployed with planned owners and threshold | Gap | Not deployed | Create Safe 1.5.0 SafeL2 vaults after recruitment and Guard review. |
| Self-hosted or restricted Safe UI | Gap | Not set up | Optional for a zero-budget start; document if skipped. |
| Delegated proposer | Gap | Address TBD | Create a non-owner proposer key. |
| Modules and guards | Partial | `FounderGuard` in PR #10; unaudited; unmerged | Independent review of the Guard; install before funding. |
| Guard owner-count matches decided model | Met | [PR #10](https://github.com/tideseal/contracts/pull/10) now enforces 3 to 5 owners (founder + 2 to 4 independent signers) and threshold >= 2 (and <= owner count). | Review the Guard before Safe creation. This docs PR does not edit #10. |
| Safe 1.5.0 SafeL2 | Partial | Founder confirmed. PR #10 notes SafeL2 `0xEdd160fEBBD92E350D4D398fb636302fccd67C7e` | Create vaults as SafeL2 1.5.0 proxies. |
| Official 1.5.0 CompatibilityFallbackHandler | Partial | Founder confirmed handler `0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4` | Keep that handler; Guard rejects a change after install. |
| Delegatecall only to MultiSendCallOnly | Partial | Founder confirmed. Safe upgrades require removing the Guard first | Document the upgrade path in operations; do not upgrade a guarded Safe in place. |
| One shared Guard for all three vaults | Partial | Founder confirmed one Guard deployment may serve OpsVault, BountyVault, and CommunityVault | Deploy one Guard and attach it to all three Safes. |
| Allowance module | N/A | No DAO agent | Vaults are fee-share Safes, not a DAO treasury. |
| Zodiac delay / timelock | Gap | Known Risk: founder decided no recovery timelock or recovery code for now | Decide before the next audit. See PR #10 `docs/SAFE-GUARD.md`. |
| Practice on testnet | Gap | Not done | Rehearse create / sign / rotate on a test Safe. |
| Low-value test transaction with every signer | Gap | No Safe | Run after creation, before fee funding. |
| Nested Safes | N/A | Not planned | Keep owners as hardware-wallet EOAs. |
| Active monitoring of Safe and signer addresses | Gap | No watcher | Add alerts for proposals, executions, and owner changes. |
| Timelock monitoring | N/A | No timelock | — |
| Immutable / redundant monitoring channels | Gap | Channels TBD | Configure two alert paths that one admin cannot silently disable. |

## Registration and documentation

Source: [Registration & Documentation](https://frameworks.securityalliance.org/multisig-for-protocols/registration-and-documentation/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Registration template | Partial | [INVENTORY.md](INVENTORY.md) with TBD fields | Fill after Safe creation. |
| Signer verification signatures | Gap | No signers | Collect joining proofs ([SIGNER-ONBOARDING.md](SIGNER-ONBOARDING.md)). |
| Named ops lead and security contact | Partial | Founder is de facto lead; vuln reports go to GitHub private reporting | Name the ops lead on the inventory. |
| Response-time SLAs | Partial | Draft table in [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md) | Confirm with signers. |
| Periodic review schedule | Gap | Not scheduled | Quarterly signer and inventory review after launch. |
| Transaction review records | Gap | No vault txs | Keep records once vaults operate. |
| Signer-update template | Partial | Template in [INVENTORY.md](INVENTORY.md) | Use on every rotation. |

## Communication

Source: [Communication Setup](https://frameworks.securityalliance.org/multisig-for-protocols/communication-setup/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Dedicated E2EE primary channel | Gap | TBD | Create Signal (or equivalent) with signers only. |
| Backup channel on another platform | Gap | TBD | Create before Safe creation. |
| Paging for critical windows | Gap | Not configured | Vaults are not a protocol pause path; still page on key compromise. |
| Channels tested | Gap | Not drilled | Test before first production signature. |

## Use-case requirements

Source: [Use Case Specific Requirements](https://frameworks.securityalliance.org/multisig-for-protocols/use-case-specific-requirements/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Separate vaults by function | Partial | Three fee shares documented; Safes not created | Deploy three Safes. |
| External / independent signer | Gap | Required by Gate 0; not recruited | Close issue #7. |
| External transaction monitoring | Gap | No external monitor | Optional at launch; add if vault balances grow. |
| Hot/cold treasury split | N/A | Fee-share vaults, not a large DAO treasury | Revisit if balances become large. |
| On-chain spend constraints for E2/E4 | Partial | Policies documented; not enforced in contracts or Guard | Founder decision: keep off-chain, or add a later Guard/policy module. |
| Protocol-upgrade timelock | N/A | Core contracts are immutable | — |
| Timelock configuration | Gap | Known Risk: no recovery or review timelock; no recovery code for now | Decide before the next audit. |
| Emergency-response multisig drills | N/A | No pause multisig | Use vault incident drills instead. |

## Joining, hardware, and seed

Sources: [Joining a Multisig](https://frameworks.securityalliance.org/multisig-for-protocols/joining-a-multisig/), [Implementation Checklist](https://frameworks.securityalliance.org/multisig-for-protocols/implementation-checklist/), [Seed Phrase Management](https://frameworks.securityalliance.org/wallet-security/seed-phrase-management/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Hardware wallet from an authorized source | Gap | Required in docs; signers not recruited | Enforce at onboarding. |
| Firmware and PIN | Gap | Same | Enforce at onboarding. |
| Backup hardware wallet | Gap | Optional in onboarding | Each signer records the choice. |
| Seed stored offline | Gap | Required; not verified | Enforce at onboarding. No seeds in repo or Codespaces. |
| Dedicated account per Safe | Gap | Required in docs | Collect three addresses per signer, or one address per Safe as recruited. |
| Address-ownership proof | Gap | Procedure written | Collect signatures before publishing owners. |
| Independence criteria applied | Gap | Criteria written in [SIGNER-ONBOARDING.md](SIGNER-ONBOARDING.md) | Founder records decisions on the inventory. |

## Transaction verification

Sources: [Safe verification](https://frameworks.securityalliance.org/wallet-security/signing-and-verification/secure-multisig-safe-verification/), [Signing process](https://frameworks.securityalliance.org/wallet-security/signing-and-verification/secure-multisig-signing-process/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Written verification runbook | Partial | [TX-VERIFICATION.md](TX-VERIFICATION.md) | Keep current with Safe 1.5.0 and BNB Chain. |
| Hash match on hardware wallet | Partial | Procedure written; not practiced | Test-Safe rehearsal. |
| Calldata decoding, including MultiSend | Partial | Procedure written | Practice a batch and an owner-change. |
| Second-signer review | Partial | Required in runbook | Enforce once signers exist. At the minimum threshold this is the last check; a higher threshold needs more reviewers. |
| Simulation | Partial | Required in runbook | Signers need a simulator account. |
| Tool diversity (CLI and a second tool) | Gap | Not practiced | Use `safe-tx-hashes-util` / Safe hash CLI plus a second decoder. |
| Address-book discipline | Gap | Inventory addresses TBD | Publish checksummed addresses. |

## Emergency, backup, OpSec, reporting, offboarding

Sources: [Emergency Procedures](https://frameworks.securityalliance.org/multisig-for-protocols/emergency-procedures/), [Backup Signing](https://frameworks.securityalliance.org/multisig-for-protocols/backup-signing-and-infrastructure/), [Personal Security](https://frameworks.securityalliance.org/multisig-for-protocols/personal-security-opsec/), [Incident Reporting](https://frameworks.securityalliance.org/multisig-for-protocols/incident-reporting/), [Offboarding](https://frameworks.securityalliance.org/multisig-for-protocols/offboarding/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Key-compromise procedure | Partial | [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md) | Drill after recruitment. |
| Lost-access procedure | Partial | Same; Known Risk: founder loss freezes vaults | Founder seed backup is mandatory. Recovery decision before the next audit. |
| Channel-compromise procedure | Partial | Same | Create backup channel first. |
| Emergency notification template | Partial | Same | Fill Safe addresses when known. |
| Emergency / channel drills | Gap | Not run | Run before funding. |
| Emergency contacts filled | Gap | TBD | Add to inventory. |
| Backup Safe UI practiced | Gap | Eternal Safe noted; not practiced | Practice with a backup RPC. |
| Backup RPC and explorer | Gap | Public RPC used in docs for tests | Signers keep a second RPC and explorer. |
| 2FA and password manager | Gap | Required; not verified | Onboarding checklist. |
| Dedicated signing device or profile | Gap | Required; not verified | Onboarding checklist. |
| Travel rules (no seed travel) | Partial | Written in onboarding | Signers acknowledge. |
| Incident reporting path | Met | [SECURITY.md](../SECURITY.md) private reporting; vault path in emergency doc | Keep both paths. |
| Incident templates | Partial | Templates in emergency doc | Use in drills. |
| Offboarding procedure | Partial | Written | Execute on first departure. |
| Offboarding timeline | Partial | 14-day draft | Founder confirms. |
| Signer rotation runbook | Partial | [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md) | Rehearse on test Safe. Founder must sign. |
| Threshold-change runbook | Partial | Threshold at least 2; higher allowed | Record any increase on the inventory. A threshold below 2 stays out of policy. |
| Token-transfer runbook | Partial | Covered by [TX-VERIFICATION.md](TX-VERIFICATION.md) | Add vault addresses when published. |
| Emergency-pause runbook | N/A | Core has no pause | Do not invent a pause path. |

## Implementation checklist (administrator)

Source: [Implementation Checklist](https://frameworks.securityalliance.org/multisig-for-protocols/implementation-checklist/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Classified with Planning & Classification | Partial | Draft in inventory | Founder confirmation. |
| Thresholds selected from classification | Partial | Threshold at least 2 decided; higher allowed | Record the live threshold when Safes exist. |
| All signers identified and verified | Gap | Issue #7 open | Recruit and collect proofs. |
| Multisig deployed with correct config | Gap | Not deployed | After Guard review. |
| Required modules configured | Partial | Guard planned; allowance N/A | Install Guard and module Guard. |
| Documented with registration templates | Partial | Inventory template | Fill TBD fields. |
| Primary and backup channels | Gap | TBD | Create channels. |
| Emergency notification tested | Gap | Not tested | Drill. |
| Emergency contacts documented | Gap | TBD | Fill inventory. |
| Regular review procedures | Gap | Not scheduled | Quarterly after launch. |
| Backup infrastructure tested | Gap | Not tested | Drill. |
| Signers completed training | Gap | No signers | Onboarding + test tx. |
| Admin understands rotation | Partial | Runbook written | Rehearse. |

## Implementation checklist (signer)

Source: [Implementation Checklist](https://frameworks.securityalliance.org/multisig-for-protocols/implementation-checklist/)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Hardware, seed, dedicated accounts | Gap | Requirements written; no signers | Complete per signer. |
| Joined channels and verified address | Gap | Channels TBD | After recruitment. |
| Understands classification and response times | Gap | Draft only | Briefing at onboarding. |
| Test transaction completed | Gap | No Safe | After creation. |
| Can verify hashes and decode calldata | Gap | Runbook written | Skills check before first real tx. |
| Backup UI and emergency procedures known | Gap | Docs written | Drill. |
| 2FA, device hygiene, incident reporting | Gap | Requirements written | Onboarding checklist. |
| Read the framework and offboarding steps | Gap | Links published here | Signer acknowledgement. |
| Practical hash / calldata / backup drills | Gap | Not run | Before funding. |
| Solana / Squads skills | N/A | EVM Safe only | — |
| Nested Safe verification | N/A | Not used | — |

## Best practices and core protocol

Sources: [Secure Multisig Best Practices](https://frameworks.securityalliance.org/wallet-security/secure-multisig-best-practices/), [SECURITY.md](../SECURITY.md)

| Item | Status | Evidence | Fix |
|---|---|---|---|
| Core contracts have no owner or upgrade path | Met | [SECURITY.md](../SECURITY.md), [AUDIT-SCOPE.md](../AUDIT-SCOPE.md) | Frozen audit candidate `fe5f56d`. |
| Vault compromise cannot change core contracts | Met | FeeRouter immutables; Safes only receive fee shares | Publish Safe addresses before deploy. |
| Minimum 3 owners | Partial | Decided: 3 to 5 owners (founder + 2 to 4 independent) | Recruit at least 2 independent signers. |
| Hardware wallets required | Partial | Written requirement | Enforce at onboarding. |
| No modules/guards without review | Partial | Guard in PR #10 with written justification | Independent Guard review before use. |
| Out-of-band verification for owner changes | Partial | Required in verification and emergency docs | Enforce in operations. |
| Vulnerability disclosure path | Met | [SECURITY.md](../SECURITY.md) | — |
| Independent audit of core or Guard | Gap | Not started | Gate 0. Do not describe either as audited. |
| Safe Guard installed on live Safes | Gap | PR #10 open; no Safe | After review, install the shared Guard before funding. |
| Published ownership map | Gap | Addresses TBD | Gate 0 exit item. |
| Known Risk: founder key loss with no timelock or recovery | Gap | Founder recorded this as a Known Risk. No recovery code for now. See PR #10 `docs/SAFE-GUARD.md` | Decide before the next audit. Until then, founder seed backup is mandatory and vaults freeze if the founder key is lost. |

## Remaining gaps that need a founder decision or a code change

Docs in this folder close procedure gaps only. These items stay open:

1. **Recruit 2 to 4 independent signers** and publish addresses ([issue #7](https://github.com/tideseal/contracts/issues/7)).
2. **Known Risk: founder key loss with no timelock or recovery.** Decide before the next audit. No recovery code for now. See [PR #10](https://github.com/tideseal/contracts/pull/10) `docs/SAFE-GUARD.md`.
3. **Guard review:** PR #10 now enforces 3 to 5 owners (founder + 2 to 4 independent signers) and threshold >= 2 (and <= owner count). The Guard is still unaudited and unmerged. Safe creation should wait for that review.
4. **E2/E4 remain off-chain:** confirm no on-chain spend Guard for v1.
5. **Channels, monitoring, drills, testnet rehearsal:** operational work after recruitment.
6. **Independent audit:** still required before deployment. Nothing here is an audit.

Resolved by the founder and removed from this list: owner cap (3 to 5 owners; PR #10 now enforces 3 to 5 owners and threshold >= 2 and <= owner count), threshold minimum 2 with higher allowed, and Safe 1.5.0 SafeL2 / official CompatibilityFallbackHandler / MultiSendCallOnly-only delegatecall / one shared Guard.

## Related

- [README.md](README.md) · [SIGNER-ONBOARDING.md](SIGNER-ONBOARDING.md) · [TX-VERIFICATION.md](TX-VERIFICATION.md) · [INVENTORY.md](INVENTORY.md) · [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md)
- [PR #10](https://github.com/tideseal/contracts/pull/10) · [Issue #7](https://github.com/tideseal/contracts/issues/7)
