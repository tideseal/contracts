# Safe Founder Guard

**Status: NOT AUDITED.** `src/safe/FounderGuard.sol` is outside the frozen core-protocol audit candidate (`fe5f56d`, code `659eb2a`). Do not describe this guard, or any Safe that uses it, as audited. It is a candidate for a later audit scope. It is not deployed.

This document is the behaviour and threat model for the guard. It does not change the core contracts, the deploy script, or the frozen audit-candidate files.

## Safe release

TIDESEAL docs did not pin a Safe version. The guard targets **Safe smart account 1.5.0**, the current Safe release deployed on BNB Chain (chain id 56) and the version Safe{Wallet} creates for new Safes.

Founder decision, 1 January 2027: all three vaults use **Safe 1.5.0 SafeL2**. The L1 `Safe` singleton is also deployed and uses the same guard hooks. Tests keep a singleton check that a vault proxy points at the SafeL2 implementation, and a separate check that the L1 singleton remains guarded if it is used.

| Contract | Address |
|---|---|
| SafeL2 1.5.0 singleton | `0xEdd160fEBBD92E350D4D398fb636302fccd67C7e` |
| Safe 1.5.0 singleton | `0xFf51A5898e281Db6DfC7855790607438dF2ca44b` |
| SafeProxyFactory 1.5.0 | `0x14F2982D601c9458F93bd70B218933A6f8165e7b` |
| CompatibilityFallbackHandler 1.5.0 | `0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4` |
| MultiSendCallOnly 1.5.0 | `0xA83c336B20401Af773B6219BA5027174338D1836` |

Safe 1.4.1 remains deployed and is not the target. A 1.4.1 Safe has no module guard, so module transactions would skip this contract.

## Intended vaults

Three Safe vaults receive the non-burn WBNB share: OpsVault, BountyVault, and CommunityVault. Each vault:

- is a Safe 1.5.0 SafeL2 proxy;
- has the founder plus 2 to 4 independent owners, so the owner count is 3 to 5;
- uses a threshold of at least 2; a higher threshold is allowed up to the owner count;
- uses this guard so the founder signature is required on every transaction, including owner changes;
- has no recovery timelock.

Founder decision, 1 January 2027: one shared `FounderGuard` deployment is attached to all three Safes. The founder address is the only immutable policy input. Independence of the other owners is an off-chain requirement. The guard can count owners; it cannot prove they are independent people.

Off-chain policies E2 and E4 stay off-chain. The guard does not enforce spending caps, invoices, POL limits, or epoch blackout windows.

## What the guard enforces

`FounderGuard` implements the Safe 1.5.0 transaction guard and module guard. The founder address is set in the constructor and cannot change. The contract has no owner, admin, upgrade path, or rescue function.

On every `execTransaction`, Safe 1.5.0 verifies signatures first and then calls `checkTransaction`. The guard requires:

1. The Safe threshold is at least 2 and no greater than the owner count, the owner count is 3 to 5, and the founder is still an owner.
2. The operation is `CALL`, or `DELEGATECALL` only to canonical MultiSendCallOnly 1.5.0.
3. The founder is one of the first `threshold` signatures. Safe ignores signatures past the threshold, so a founder signature appended after the other threshold signatures does not count.
4. A direct self-call cannot remove or replace the guard, enable a module, change the fallback handler, remove or swap out the founder, lower the threshold below 2, or move the owner count outside 3..5.

After execution, `checkAfterExecution` re-reads Safe storage and requires:

- the transaction guard is still this contract;
- the module guard is still this contract;
- the fallback handler is still the canonical 1.5.0 CompatibilityFallbackHandler;
- no modules are enabled;
- threshold, owner count, and founder ownership still hold.

The post-check is what stops a `MultiSendCallOnly` batch from hiding `setGuard`, `enableModule`, `swapOwner`, or `setFallbackHandler` behind an outer call whose `to` is not the Safe.

`checkModuleTransaction` always reverts. Module executions have no owner signatures, so they cannot satisfy founder-required signing.

## Signature types

Safe 1.5.0 accepts four signature encodings. The guard treats each as a founder signature only when the recovered or encoded owner is the immutable founder.

| Type | Safe encoding | Guard treatment |
|---|---|---|
| ECDSA | `v` = 27 or 28, `ecrecover` over the Safe transaction hash | Accepted when recovery returns the founder. |
| `eth_sign` | `v` > 30; Safe subtracts 4 and recovers over the Ethereum signed-message prefix | Accepted on the same founder match. |
| Approved hash | `v` = 1, owner address in `r` | Accepted when `r` is the founder. Safe accepts this form if the founder previously called `approveHash` for this transaction hash, or if the founder is `msg.sender` of `execTransaction`. An approved hash from an independent owner does not satisfy the founder requirement. |
| Contract signature, EIP-1271 | `v` = 0, contract address in `r`, signature bytes in the dynamic part | Accepted when `r` is the founder. Safe 1.5.0 already requires `isValidSignature(bytes32,bytes)` to return `0x1626ba7e`. The guard does not call the founder contract again. A contract signature from a non-founder owner does not satisfy the founder requirement. |

The founder may be an EOA or an ERC-1271 contract. The planned TIDESEAL founder key is an EOA.

## Bypass review

| Bypass | Handling |
|---|---|
| Two independent owners sign without the founder | Rejected. Founder must be inside the threshold signatures. |
| Founder signature appended past the threshold | Rejected. Only the first `threshold` signatures are inspected. |
| `approveHash` / `msg.sender` approved-hash path without the founder | Rejected unless the founder is the approved-hash owner in the threshold set. |
| `setGuard` to zero or to another guard | Rejected in the pre-check for a direct self-call, and by the post-check if batched. The transaction that first installs the guard is unguarded, because Safe reads the guard slot before execution. |
| `enableModule` | Rejected. Modules are not part of the vault design. |
| Module enabled before the guard, then `execTransactionFromModule` | Transaction guard does not see module executions. Install the module guard as well. After that, module execution reverts. A leftover module also makes later owner transactions fail the post-check until `disableModule` succeeds. |
| `setModuleGuard` after installation | Rejected, except one installation of this same guard if the transaction guard is already active and the module guard is not yet this contract. |
| Delegatecall to arbitrary code that clears the guard slot | Rejected. Only MultiSendCallOnly may be delegatecalled. |
| Delegatecall to canonical MultiSend, which allows nested delegatecall | Rejected. |
| MultiSendCallOnly batch that calls `setGuard(0)` or swaps out the founder | Inner calls can run, then the post-check reverts the whole Safe transaction. |
| `setFallbackHandler` to an arbitrary handler | Rejected. The vault must keep the canonical 1.5.0 CompatibilityFallbackHandler. Safe 1.5.0 fallback uses `CALL`, so a handler cannot rewrite Safe storage, but an arbitrary handler is still locked out. |
| `swapOwner` or `removeOwner` removing the founder | Rejected in the pre-check and by the post-check. |
| `changeThreshold` below 2 | Rejected. Threshold 2 and any higher threshold up to the owner count are allowed. |
| Owner count below 3 or above 5 | Rejected. |
| Safe implementation upgrade | Standard Safe upgrades use delegatecall to a migration contract. That delegatecall is rejected while this guard is installed. Founder decision, 1 January 2027: upgrading the Safe means removing the guard first. The guard itself provides no removal path, so removal is not possible through a guarded transaction. |
| E2 / E4 policy breach | Not enforced. Those rules remain off-chain Safe policy. |

## Known risk: founder key loss

**Known risk, to be decided before the next audit.** There is no recovery timelock and no backup admin. The founder signature is required on every transaction, including owner rotation.

If the founder key is lost, all three vaults freeze: OpsVault, BountyVault, and CommunityVault. Independent owners cannot move funds, replace the founder, remove the guard, or install a recovery module. If the founder key is compromised, the founder still needs enough independent owners to reach the current threshold, but the founder can approve any transaction that the other required owners also sign.

Seed backup and hardware-wallet custody of the founder key are operational requirements. This guard does not add recovery code. Whether to add a recovery path is undecided and must be settled before the next audit.

## Setup order

Do this before any vault receives funds:

1. Create the Safe 1.5.0 SafeL2 proxy from the official factory, with the founder and 2 to 4 other owners, threshold at least 2, and fallback handler `0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4`. Confirm the proxy singleton is `0xEdd160fEBBD92E350D4D398fb636302fccd67C7e`. Do not pass a setup delegatecall that enables modules.
2. Confirm `getModulesPaginated` is empty.
3. Execute `setModuleGuard(guard)` and `setGuard(guard)`. The `setGuard` transaction is not checked by the guard. If the module guard is installed after `setGuard`, that `setModuleGuard` transaction must include the founder signature, and it is the only allowed module-guard change.
4. Call `assertSafeConfig(safe)` and confirm it does not revert.
5. Repeat for OpsVault, BountyVault, and CommunityVault.

Until step 3 finishes, the Safe is an ordinary threshold-2 multisig. Do not fund it in that window.

## Tests

Local tests etch the official Safe 1.5.0 runtime bytecode copied from BNB Chain, because `foundry.toml` only allows Foundry file reads under `./deployments`. Fork tests use the live contracts.

```bash
forge test --match-path "test/safe/*"
RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org \
  forge test --match-path "test/fork/FounderGuard.fork.t.sol" -vv
```

Recorded on 1 January 2027:

- Local Safe guard suite: 32 unit tests, 4 fuzz tests at 512 runs, and 1 invariant suite with 2 invariant functions. The boundary coverage includes owner counts 2, 3, 5, and 6 and thresholds 1, 2, and 3. `forge test --match-path "test/safe/*"` passed 37 tests.
- BSC fork suite: 5 tests passed against the live SafeL2 singleton, Safe singleton, and proxy factory.
- Full `forge test` without fork env: **191 passed, 0 failed, 6 skipped**.

## Slither

Slither 0.11.6 was run on `src/safe/FounderGuard.sol` with `--exclude-dependencies`. The rerun reported 3 informational results:

| Detector | Triage |
|---|---|
| `unused-return` on `getModulesPaginated` | Fixed by checking the returned `next` pointer as well as the module array length. |
| `assembly` in `_signatureSplit` and `_storageAddress` | Intentional. Signature packing matches Safe, and the guard address is read from the documented Safe storage slot because Safe 1.5.0 has no public `getGuard()`. |
| `cyclomatic-complexity` on `_rejectForbiddenSelfCall` | Informational. The function is the direct-call denylist; the post-check remains the batch backstop. |

No High or Medium impact finding was reported for the guard. This is not an audit.

## Founder decisions (1 January 2027)

1. All three vaults use Safe 1.5.0 SafeL2. The L1 singleton check stays in the tests.
2. The fallback handler stays locked to the official Safe 1.5.0 CompatibilityFallbackHandler.
3. Delegatecall is allowed only to the official MultiSendCallOnly. Upgrading the Safe means removing the guard first.
4. Owner count is locked at 3 to 5. Threshold is locked at 2 or higher.
5. One shared guard contract is used for all three vaults.
6. Founder key loss remains a known risk with no timelock or recovery. It must be decided before the next audit. No recovery code is included now.
