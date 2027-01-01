# Signer onboarding and requirements

> Status: **not audited, not deployed**. No Safe exists yet. This page is the joining bar for [issue #7](https://github.com/tideseal/contracts/issues/7). It is not a claim that signers have been recruited or that any vault is live.

Framework: [Joining a Multisig](https://frameworks.securityalliance.org/multisig-for-protocols/joining-a-multisig/), [Implementation Checklist](https://frameworks.securityalliance.org/multisig-for-protocols/implementation-checklist/), [Secure Multisig Best Practices](https://frameworks.securityalliance.org/wallet-security/secure-multisig-best-practices/), [Seed Phrase Management](https://frameworks.securityalliance.org/wallet-security/seed-phrase-management/), [Personal Security (OpSec)](https://frameworks.securityalliance.org/multisig-for-protocols/personal-security-opsec/).

## Role

Each of OpsVault, BountyVault, and CommunityVault is owned by:

- the founder (required signer on every transaction once the Safe Guard in [PR #10](https://github.com/tideseal/contracts/pull/10) is installed);
- **2 to 4 independent signers** (3 to 5 owners total);
- **threshold at least 2** (higher allowed).

Independent signers review and co-sign vault transactions. They cannot move core-protocol funds, mint, pause, or upgrade contracts. They can, with the founder, move that vault's WBNB (and any later assets the vault holds).

The decided owner cap is 5. PR #10 now enforces 3 to 5 owners (founder + 2 to 4 independent signers) and threshold >= 2 (and <= owner count). Recruitment may confirm up to 4 independent signers.

## Independence criteria

An independent signer must meet all of the following. The founder records the decision on [INVENTORY.md](INVENTORY.md).

1. **Not the founder** and not a wallet the founder controls.
2. **Separate person.** Two addresses controlled by the same person count as one signer.
3. **No shared seed, device, or custody** with the founder or with another independent signer.
4. **Able to refuse.** The signer must be willing to withhold a signature when verification fails, including on founder-proposed payments.
5. **Reachable** on the primary and backup channels in [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md).
6. **No undisclosed conflict** that would make a vault payment a self-payment without a second reviewer. E2 still requires an invoice plus a co-signer; founder approval is never the sole approval for the founder's own payment.

SEAL recommends at least one required signer external to the organization for high-value treasuries. TIDESEAL vaults start small and grow with fees. External independent signers are the Gate 0 plan; they are not in place yet.

## Hardware wallet

Every signer, including the founder, must use a hardware wallet.

- Buy the device from the manufacturer or an authorized reseller. Do not use a device received at a conference, from a marketplace stranger, or already unboxed.
- Install current firmware from the vendor. Set a PIN. Do not share the PIN.
- Generate the seed on the device. Never type a seed into a computer, phone, Codespace, chat, or this repository.
- Keep the seed offline. Paper or metal backups in secure, separate locations. No photos, cloud, email, password manager, or travel with the seed.
- If the seed is viewed, photographed, typed, or suspected exposed, treat the key as compromised and rotate it. See [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md).
- A backup hardware wallet with the same seed is optional. If used, store it separately from the primary device. SEAL notes that replicated seeds change the threat surface; document the choice on the inventory.

SEAL Hardware Wallet Setup is referenced from the [Implementation Checklist](https://frameworks.securityalliance.org/multisig-for-protocols/implementation-checklist/). Seed rules: [Seed Phrase Management](https://frameworks.securityalliance.org/wallet-security/seed-phrase-management/).

## Dedicated keys and dedicated device

- Use a **fresh hardware-wallet address for each Safe**. Same seed and derivation path, different address index. Label the three addresses OpsVault, BountyVault, and CommunityVault.
- Seed compromise still affects every derived address. Dedicated indexes help signing clarity; they do not isolate a leaked seed.
- Do not reuse a Safe signer key as the deployer key, keeper key, or a personal spending wallet.
- Sign from a dedicated browser profile. Prefer a device used only for signing when the signer can provide one. Keep the OS updated, disk encrypted, and screen lock on.
- Never put a signer key, seed, PIN, or `.env` file in this repository or in Codespaces.

## Key hygiene and OpSec baseline

Before the first production signature, each signer confirms:

- [ ] Hardware wallet, current firmware, PIN set
- [ ] Seed stored offline; no digital copy
- [ ] Dedicated address per Safe
- [ ] Password manager and 2FA on email and chat accounts (hardware security key preferred)
- [ ] Phone number removed from account recovery where the platform allows
- [ ] Signal (or the chosen primary channel) with safety numbers verified out of band
- [ ] Can decode a Safe transaction and match the hash on the hardware wallet ([TX-VERIFICATION.md](TX-VERIFICATION.md))
- [ ] Knows the emergency path if the key, device, or chat account is lost or compromised

## Joining proof

Each signer proves control of the address that will be added as an owner.

1. Create the dedicated hardware-wallet address for that Safe.
2. Sign this message with that key (plain text, not hex):

```text
[handle or name] intends to join TIDESEAL [OpsVault|BountyVault|CommunityVault] with signer [checksummed address]
```

3. Share the message and signature with the founder. Entity affiliation is enough; doxing is not required.
4. The founder verifies the signature (for example BscScan verified signatures, or an equivalent local verifier) and records the address, handle, and verification date on [INVENTORY.md](INVENTORY.md).
5. After the Safe exists, complete a low-value test transaction that every signer verifies and signs. Do not fund a vault before owners, threshold, and the Guard are confirmed.

Until Safe addresses exist, the joining message may name the vault (`TIDESEAL OpsVault`) instead of a Safe address. Re-sign against the published Safe address before that vault receives fees.

## Training before first real use

Read:

- this page
- [TX-VERIFICATION.md](TX-VERIFICATION.md)
- [COMMUNICATION-AND-EMERGENCY.md](COMMUNICATION-AND-EMERGENCY.md)
- [SEAL Safe verification](https://frameworks.securityalliance.org/wallet-security/signing-and-verification/secure-multisig-safe-verification/)
- [SEAL emergency procedures](https://frameworks.securityalliance.org/multisig-for-protocols/emergency-procedures/)

Practice hash verification and calldata decoding on a test Safe before any mainnet vault holds funds. Recruitment and that rehearsal are still open.

## What signers must refuse

Do not sign when:

- the Safe address, network, or nonce is wrong;
- the hardware-wallet hash does not match an independent hash tool;
- calldata does not match the written purpose;
- the destination was copied from chat, explorer history, or a lookalike address;
- the request arrived only on a compromised or unverified channel;
- the transaction would remove the founder, change threshold away from 2, remove the Guard, or enable a module.

See [TX-VERIFICATION.md](TX-VERIFICATION.md) for the full checklist.
