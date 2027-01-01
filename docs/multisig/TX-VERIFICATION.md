# Safe transaction verification runbook

> Status: **not audited, not deployed**. No Safe exists yet. Practice this runbook on a test Safe before any vault holds funds. This is not an audit of Safe, the Guard, or TIDESEAL.

Framework: [Safe Multisig: Step-by-Step Verification](https://frameworks.securityalliance.org/wallet-security/signing-and-verification/secure-multisig-safe-verification/), [Verifying Multisig Transactions](https://frameworks.securityalliance.org/wallet-security/signing-and-verification/secure-multisig-signing-process/), [Token Transfer Runbook](https://frameworks.securityalliance.org/multisig-for-protocols/runbooks/token-transfer/), [Tools & Resources](https://frameworks.securityalliance.org/wallet-security/tools-and-resources/).

Hash verification shows that the hardware wallet is signing the proposed Safe transaction. It does **not** show what that transaction does. Decode the calldata every time.

## Roles

| Role | Who | Duty |
|---|---|---|
| Proposer | Founder, a signer, or a delegated proposer that is **not** an owner | Writes the purpose, destination, amount, and how to check it. Submits the Safe transaction so hash tools can read it. |
| Signer | Founder and independent signers | Independently verifies hash and calldata, then signs on a hardware wallet. |
| Second reviewer | A different signer from the proposer | Repeats hash and calldata checks. Required for every vault transaction. |
| Executor | Prefer a non-signer, or a signer who re-verifies as if signing | Submits `execTransaction` after threshold is met. Avoid "sign and execute" as the last step. |

A delegated proposer is recommended so the first signer is not also inventing the payload. That proposer address is TBD and must hold no vault funds.

## Before opening the Safe

1. Open the Safe from a bookmark or from the published address on [INVENTORY.md](INVENTORY.md). Do not pick a Safe from the dashboard list. Anyone can create a lookalike Safe and add your address.
2. Confirm chain ID **56** (BNB Smart Chain) and the **full** checksummed Safe address, not only the first and last four characters.
3. Read the written purpose. If the purpose is unclear, do not sign.

## Verification steps (every signer)

Complete every box. A co-signer's message is not an independent source for an address or amount.

```text
[ ] Correct Safe address (full checksum, from inventory)
[ ] Correct network (BNB Smart Chain, chain ID 56)
[ ] Expected nonce
[ ] Guard still this vault's FounderGuard (after PR #10 is installed)
[ ] Target contract is the intended contract
[ ] Calldata decoded: function, recipient, token, amount, and any batch inner calls
[ ] Destination taken from the inventory or another authoritative source, not chat or explorer history
[ ] Simulation reviewed (Tenderly or equivalent); decoded effect matches the simulation
[ ] Domain hash matches this Safe
[ ] Message hash matches the hardware wallet display, entire hash, not only the ends
[ ] Second signer has independently reviewed the same fields
[ ] Founder signature will be inside the first `threshold` signatures (threshold at least 2)
```

### 1. Propose

The proposer records:

- vault name and Safe address (when published);
- nonce;
- `to`, `value`, `data`, `operation`;
- plain-language purpose;
- how a signer should check destination and amount.

Submit the transaction to the Safe so verification tools can load it. For a first-time recipient, send a small test transfer first when the payment is material.

### 2. Recompute the Safe transaction hash

Use at least one independent tool. For material transfers, use two tools or two devices.

**pcaversaccio `safe-tx-hashes-util`** (or the maintained `safe-hashes` / Safe hash CLI):

```bash
# After the transaction is proposed. Replace placeholders; Safes are not deployed yet.
./safe_hashes.sh --network bsc --address [SAFE_ADDRESS] --nonce [NONCE]
```

Use `--interactive` if the Safe API is unavailable. Interactive mode does not decode calldata; decode it yourself in step 3.

**OpenZeppelin Safe Utils** (web): checksummed Safe address, network, nonce. Review domain hash, message hash, and decoded calldata.

**Local rebuild** (no Safe API): read `nonce`, `to`, `value`, `data`, `operation`, and gas fields from the proposal, then compare with `cast` or another local EIP-712 hasher. Prefer a local tool for high-value transfers.

Addresses must be checksummed. Tools that need the Safe API only see a transaction after it is proposed.

### 3. Decode calldata

Hash match is not enough.

1. Copy `data` from the hash tool or the Safe proposal, not from a chat paste alone.
2. Decode with Foundry `cast decode-calldata`, [calldata.swiss-knife.xyz](https://calldata.swiss-knife.xyz), or the hash tool's decoder.
3. Confirm function selector, target, recipient, token, and amount.
4. If `operation` is `1` (`DELEGATECALL`), stop unless the target is the canonical Safe 1.5.0 MultiSendCallOnly (`0xA83c336B20401Af773B6219BA5027174338D1836`) and every inner call is decoded.
5. For MultiSend, decode **each** inner call. Reject unexpected `approve`, `setApprovalForAll`, `setGuard`, `enableModule`, owner changes, or threshold changes.

Red flags: unknown selector, unverified target, simulation that disagrees with the decoded call, batch when a single transfer was described, address that differs from the inventory.

TIDESEAL vault calls that need extra review:

- WBNB or token transfers (E2 pay, bounty, community);
- E4 POL swaps and LP actions (OpsVault only, after Gate 1, under published E4 limits);
- `addOwnerWithThreshold`, `removeOwner`, `swapOwner` (founder cannot be removed; threshold stays at least 2; owner count stays 3 to 5);
- any Guard, module, or fallback-handler change (Guard removal must fail after installation).

### 4. Hardware wallet

1. Connect the dedicated hardware-wallet address for **this** Safe.
2. Compare the **entire** hash on the device with the independently computed message hash.
3. If the device can show decoded fields, confirm they match step 3.
4. Sign only after the match. Then tell the channel: `checked, signed, N more required`.

Never approve a hash on a software wallet as a substitute for the hardware-wallet check.

### 5. Second-signer review

Threshold at least 2 means the required signatures execute immediately. There is no recovery timelock and no public delay window.

- The second signer repeats steps 2–4. Copying the first signer's "looks good" is not a review.
- For owner changes, Guard installation, and first-time recipients, confirm identity on a second channel (video call or a previously verified handle) in addition to the signed message.
- If the two reviewers disagree, do not execute. Resolve the mismatch in the primary channel.

### 6. Execute and record

1. Re-verify before execution. Execution is a new signing event for the outer `execTransaction`.
2. Prefer sign-only, then execute. Avoid combining the last signature with execution.
3. Confirm the transaction on a block explorer (BscScan; keep a backup explorer).
4. Record date, vault, nonce, purpose, proposers, signers, tx hash, and outcome. Keep records for at least 3 years once vaults are live.

## Founder-required Guard notes

After [PR #10](https://github.com/tideseal/contracts/pull/10) is installed:

- Two independent signers without the founder cannot execute.
- A founder signature appended after two other signatures does not count. Safe only checks the first `threshold` signatures.
- `approveHash` from an independent owner does not satisfy the founder requirement.
- Founder unavailability blocks every vault transaction, including rotation of a lost independent-signer key.

Until the Guard is installed, a Safe is an ordinary multisig at its configured threshold. Do not fund it in that window.

## If the Safe UI is down

Use a backup client such as [Eternal Safe](https://github.com/eternalsafe/wallet) with your own RPC, then repeat this entire runbook. Backup UIs are for emergencies and still need hash and calldata checks. See [Backup Signing & Infrastructure](https://frameworks.securityalliance.org/multisig-for-protocols/backup-signing-and-infrastructure/). Backup UI practice has not been run yet.
