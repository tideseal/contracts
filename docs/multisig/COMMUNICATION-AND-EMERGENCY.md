# Communication, emergency response, and signer rotation

> Status: **not audited, not deployed**. Channels, contacts, and Safe addresses are **TBD**. Procedures below are the Gate 0 plan. They have not been drilled.

Framework: [Communication Setup](https://frameworks.securityalliance.org/multisig-for-protocols/communication-setup/), [Emergency Procedures](https://frameworks.securityalliance.org/multisig-for-protocols/emergency-procedures/), [Incident Reporting](https://frameworks.securityalliance.org/multisig-for-protocols/incident-reporting/), [Signer Rotation Runbook](https://frameworks.securityalliance.org/multisig-for-protocols/runbooks/signer-rotation/), [Offboarding](https://frameworks.securityalliance.org/multisig-for-protocols/offboarding/), [Backup Signing](https://frameworks.securityalliance.org/multisig-for-protocols/backup-signing-and-infrastructure/).

## Decided constraints

- Threshold at least 2 (higher allowed). Founder signature required on every transaction after the Guard in [PR #10](https://github.com/tideseal/contracts/pull/10) is installed.
- No recovery timelock. There is no delayed review window and no backup admin.
- Core contracts cannot be paused. Vault incidents cannot freeze `BurnEngine`, `FeeRouter`, or the LP.
- Founder key loss is a **Known Risk**: all three vaults freeze. Independent signers cannot replace the founder, remove the Guard, or move vault funds. Decide before the next audit; no recovery code for now. See PR #10 `docs/SAFE-GUARD.md`.

## Channels (fill before Safe creation)

| Role | Platform | Members | Status |
|---|---|---|---|
| Primary | Signal recommended (E2EE) | Founder + independent signers only | TBD |
| Backup | Different platform from primary (for example a second messenger) | Same membership | TBD |
| Public status | GitHub `tideseal/contracts` | Public | Exists; not for secrets or live incident coordination |
| Vulnerability reports | GitHub private vulnerability reporting | Reporter + maintainers | Exists; see [SECURITY.md](../SECURITY.md) |
| Paging | TBD | Signers | Not configured |

Rules:

- Verify Signal safety numbers out of band.
- Do not paste seeds, PINs, or hardware-wallet secrets in any channel.
- Transaction requests need the written purpose and verification notes from [TX-VERIFICATION.md](TX-VERIFICATION.md). A chat message alone is not enough to sign.
- If the primary channel is compromised, switch to the backup channel and treat recent primary messages as suspect.
- Test both channels before the first production signature, then quarterly.

## Response expectations (draft)

Vault operations are routine, not a protocol pause path.

| Class | Target | Notes |
|---|---|---|
| Routine vault tx | 24–48 hours | Full verification |
| Suspected key or channel compromise | Immediate notice; rotate as soon as the founder and enough independent signers meet the threshold | Founder must be available |
| Founder unavailable | Vaults wait | No bypass |

## Incident notice template

```text
Subject: [URGENT] TIDESEAL vault incident - [OpsVault|BountyVault|CommunityVault|all]

- Safe address: TBD
- Incident type: [key compromise / lost access / channel compromise / UI failure]
- Time of discovery:
- Reporting signer:
- Summary:
- Actions taken:
- Available signers (need founder + enough independent signers to meet the threshold):
- Communication status:
```

Report suspected key compromise immediately on primary and backup channels. Use GitHub private vulnerability reporting for contract bugs. Do not put exploit details or secrets in a public issue.

## Key compromise (independent signer)

1. Stop non-emergency vault transactions.
2. Notify founder and other signers on both channels.
3. Isolate the device. Do not reuse the compromised key.
4. Create a new hardware-wallet address, prove ownership, and rotate with `swapOwner` / add+remove. Founder signature required. Threshold stays at least 2. Owner count stays 3 to 5.
5. Update [INVENTORY.md](INVENTORY.md) and channel membership.
6. Confirm the new signer can verify and sign a test transaction.

If the compromised key already co-signed a pending transaction with the founder, do not execute it. Propose a replacement after rotation.

## Key compromise or loss (founder)

1. Stop vault operations. Independent signers cannot rotate the founder under the decided Guard.
2. If a backup device with the same founder seed still works, use it only after confirming the seed was not exposed.
3. If the founder seed is lost or exposed, all three vaults freeze. There is no timelock recovery. Publish a factual status note; do not invent a recovery path.
4. Core contracts, LP, and permissionless functions continue. Only vault balances are stuck.

This is the main liveness trade-off of founder-required signing plus no recovery timelock. Extra independent signers improve availability when an independent key is lost. They do not restore a lost founder key.

## Lost independent-signer access (not compromised)

1. Try the backup device if one exists.
2. Notify the team on the backup channel.
3. Verify identity by video call or another pre-arranged method.
4. New hardware wallet, joining proof, founder + remaining independent signer rotate the owner.
5. If too few independent signers remain reachable to meet the threshold with the founder, vaults cannot execute until a replacement is added. Adding an owner still needs the founder and enough current independent signers to meet the threshold.

## Communication-account compromise

1. Alert on the backup channel.
2. Ignore transaction requests from the compromised account.
3. Recover the account, enable 2FA / registration lock, review sessions.
4. Re-verify any pending vault transaction from scratch.

## Signer rotation and offboarding

Follow [SEAL signer rotation](https://frameworks.securityalliance.org/multisig-for-protocols/runbooks/signer-rotation/) with TIDESEAL limits:

- Keep threshold at least 2. A higher threshold is allowed.
- Keep the founder as an owner.
- Keep at least 2 independent signers.
- Keep 3 to 5 owners total. PR #10 now enforces 3 to 5 owners (founder + 2 to 4 independent signers) and threshold >= 2 (and <= owner count).
- New signer completes [SIGNER-ONBOARDING.md](SIGNER-ONBOARDING.md) first.
- Verify the owner change on-chain, update the inventory, remove the departing signer from channels, and ask them to wipe local signing state.

Target: complete a non-emergency removal within 14 days of the decision. Compromise rotations start immediately.

A threshold below 2 is out of policy. Raising the threshold above 2 is allowed and must be recorded on the inventory.

## Emergency pause

Not applicable to core contracts. There is no `pause()`. Do not draft a pause transaction against TIDESEAL core.

If a vault UI is down, use backup signing infrastructure and the same verification runbook. Delay non-urgent vault payments until the primary UI is trusted again.

## Drills (not yet run)

- Channel check: quarterly
- Backup UI + backup RPC: before first funding, then twice a year
- Lost independent-signer tabletop: before first funding
- Founder-unavailable tabletop: before first funding (expected result: vaults freeze)

Record drill dates on [INVENTORY.md](INVENTORY.md) when they happen.

## Trade-offs the founder accepted

| Choice | Benefit | Cost |
|---|---|---|
| Threshold at least 2, higher allowed | Minimum of two signatures; a higher threshold can be set later | SEAL treasury examples still use higher default thresholds |
| Founder signature required | Independent signers cannot move funds without the founder | Founder is a liveness single point |
| No recovery timelock | No delayed admin path and no timelock key to lose | Known Risk: founder key loss freezes vaults; decide before the next audit; no recovery code for now |
| Guard not yet merged or audited | Policy can still change before Safe creation | Safes must not be funded until Guard review and install |
