# Deploy rehearsal report

> Status: pre-launch, not deployed on mainnet. No TSEA token exists on mainnet. This report records a local-fork rehearsal, a chain-97 simulation, and a later real chain-97 testnet deploy. It is not an audit, not a mainnet deployment, and not a claim that Gate 0 is closed.

Rehearsal date: 1 January 2027. Frozen audit-candidate commit on `main`: `fe5f56d` (code `659eb2a`). The audited files `src/`, `script/Deploy.s.sol` and `script/DeployLib.sol` were not modified.

## What was rehearsed

1. The frozen `script/Deploy.s.sol` was dry-run and then broadcast to a local anvil fork of BSC mainnet only.
2. Post-deploy state was checked against the frozen parameters.
3. Failure cases for the three sequential transactions were rehearsed on a second local fork, including recovery.
4. PancakeSwap v3 and WBNB were verified on BSC testnet from official sources and on-chain wiring.
5. A chain-97 simulation was run with a rehearsal wrapper outside the audit scope. A later real chain-97 testnet deploy on 2027-01-01 is recorded below. That deploy is testnet only, not mainnet.

Placeholder vaults and founder addresses were anvil default accounts. They are not the future Safe addresses. The founder still needs a dry run of the frozen script with the intended deployer and the published Safes before Gate 0 can close.

## Local fork of BSC mainnet

Public Binance dataseed endpoints answered `eth_call` at `latest` but are not archive nodes. An anvil fork of `https://bsc-dataseed.bnbchain.org` later failed `FeeVault.collect()` with `missing trie node`. The successful rehearsal used archive endpoint `https://bsc-mainnet.public.blastapi.io`.

```bash
# archive-capable fork; do not use a public mempool
anvil --fork-url https://bsc-mainnet.public.blastapi.io --chain-id 56 --gas-limit 140000000 --port 8546

export DEPLOYER=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
export TIDESEAL_OPS_VAULT=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
export TIDESEAL_BOUNTY_VAULT=0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
export TIDESEAL_COMMUNITY_VAULT=0x90F79bf6EB2c4f870365E785982E1f101E93b906
export TIDESEAL_FOUNDER=0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65

forge script script/Deploy.s.sol:Deploy --rpc-url http://127.0.0.1:8546 --sender $DEPLOYER
forge script script/Deploy.s.sol:Deploy --rpc-url http://127.0.0.1:8546 --sender $DEPLOYER --unlocked --broadcast --slow
```

`--unlocked` talks only to the local anvil accounts. No private key was passed on the command line.

Repeatable helper: `script/rehearsal/rehearse-fork.sh`.

The well-known anvil account `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266` already had nonce **28527** on the live BSC fork. Predicted CREATE addresses used that live nonce and matched the landed contracts.

### Broadcast result

Three sequential transactions from the frozen script succeeded on the local fork.

| Tx | Action | Status | Gas used | Hash |
|---|---|---|---:|---|
| 1 | CREATE `Bootstrap` | success | 4,412,120 | `0x527699fb66b9f00cc6041ee2f5554d3039d0c46afda7dae84f81180c507c899b` |
| 2 | CREATE `BurnEngineDeployer` | success | 2,183,841 | `0x81f07995c6f21a5c0d0ce24e41900602163bd586c24a2d7c7adec50c7b959080` |
| 3 | `Bootstrap.deploy(cfg)` | success | 9,929,389 | `0xc17ed3e445bd13ff5edb4feae1ffd4133a59ff2dd023071445f7e5089e24b354` |
| | **Total** | | **16,525,350** | |

Forge simulation estimated 23,241,999 gas for the script as a whole. Receipts are the figures to use for funding.

These hashes exist only on the local fork. They are not mainnet transactions.

### Predicted vs landed addresses

Deployer nonce 28527:

| Contract | Predicted / landed |
|---|---|
| Bootstrap | `0xDd958d70572c7BBF7b3B93cF833Dcf914E5B3F15` |
| BurnEngineDeployer | `0xA52Ee3976462BD9BcDD591822b71363E8deE613A` |
| TSEA | `0x7cA2c59739486C92B11761F40FE5f906645E1E0F` |
| FeeRouter | `0xfd91846849c6f56839957E0f4148b1a6b8D6C0A5` |
| FounderPool | `0x2f8Cc412ce4d8A6e96Eb3a70b23A03db9e8EA607` |
| FounderLock | `0x4c62F9719d56b1f3b9aB641BDab29A7b27A043aF` |
| FeeVault | `0x8a45e0f7ad0b5ADFcbAB48089b0C6a25f24cdBB3` |
| BurnEngine | `0xC49966bbA0C0ae52e1cf2f0d7bEAa6BcB6D1948c` |
| Pool | `0x1A3e372EDE7fD12E465cf02640d5AE7706793D2f` |

TSEA was token0. Read-only `Deploy.verify(...)` completed without reverting.

### Post-deploy checks

| Check | Result |
|---|---|
| `TSEA.totalSupply()` | `999999999999999999999999112` (888 wei dust burned; bound is 1e6 wei) |
| FounderPool TSEA | 40,000,000 |
| Pool TSEA | 960,000,000 minus 888 wei |
| Bootstrap / FeeVault / FounderLock TSEA | 0 |
| Redeem remaining / Commitment unvested / `lastVestMonth` | 5,000,000 / 35,000,000 / 36 |
| Strike | `108751725172` wei per TSEA |
| LP NFT owner | FeeVault |
| LP pair / fee / ticks | TSEA/WBNB, 2500, `-160350` .. `-38250` |
| LP liquidity | `317292566134313159583073` |
| Pool `slot0` | tick `-160350`, `sqrtPriceX96 = 26127488260606905400530315` |
| Factory `getPool(TSEA, WBNB, 2500)` | equals `bootstrap.pool()` |
| `bootstrap.done` / helper `used` | true / true |
| FeeRouter split constants | TSEA burned in `route()`; WBNB `OPS_BPS=500`, `BOUNTY_BPS=300`, `COMMUNITY_BPS=200`, remainder to BurnEngine |
| `FeeVault.collect()` at launch | success, gas 116,326 (`0x1c666`) |
| Admin / upgrade selectors | `owner`, `transferOwnership`, `renounceOwnership`, `upgradeTo`, `withdraw`, `sweep`, `rescue`, `mint`, `pause` all absent or reverting on the eight protocol contracts |

Fee routing was exercised after the as-deployed checks:

- A real swap path generated LP fees. `FeeVault.collect()` burned **18,604.285925159488656056 TSEA** and split **0.008499999999999999 WBNB** as 0.007650000000000002 / 0.000424999999999999 / 0.000254999999999999 / 0.000169999999999999 (90/5/3/2).
- An independent donate-and-`route()` of 1,000 TSEA and 1 WBNB burned 1,000 TSEA and split 0.90 / 0.05 / 0.03 / 0.02 WBNB.

## Failure cases for three sequential transactions

The three broadcasts are not atomic as a group. `Bootstrap.deploy` itself is atomic.

### After tx 1 only

`Bootstrap` landed, `done == false`, helper and TSEA had no code. No protocol token existed. The unused Bootstrap has no admin surface.

### After tx 1 and tx 2, before tx 3

Helper landed, `used == false`, `controller == Bootstrap`. Still no TSEA.

### Tx 3 sent without tx 2

A raw `Bootstrap.deploy` call with the predicted helper address reverted on-chain because the helper had no code. Receipt status `0x0`, gas used **7,474,760**, nonce consumed. `done` stayed false and TSEA was not left behind.

### Deployer nonce consumed between tx 1 and tx 2

A dummy transfer from the deployer consumed the nonce reserved for tx 2. A later send with the stale nonce failed `nonce too low`. The predicted helper address stayed empty. Re-running the frozen script from the new nonce simulates a **new** Bootstrap; it does not resume the unused one.

Manual resume of the **same** Bootstrap worked on the fork: deploy `BurnEngineDeployer(originalBootstrap)` at the current nonce, then call the original `Bootstrap.deploy` with that helper address. The frozen script cannot perform that resume. Prefer a private RPC and an unused deployer key so this path is not needed.

### Pool front-run between tx 2 and tx 3

Anyone can call PancakeSwap NPM `createAndInitializePoolIfNecessary` for the predicted TSEA/WBNB/2500 pair before TSEA exists. The rehearsal initialized that pool at tick `-160300` instead of `-160350`.

- `forge script --broadcast` of tx 3 refused to send because local simulation reverted `PoolTickMismatch`. Nonce stayed unchanged.
- A raw tx 3 send landed and reverted `PoolTickMismatch`. Gas used **2,639,231**. `done` stayed false, helper `used` stayed false, TSEA code size stayed 0. The wrong pool remained at the predicted TSEA address.

Recovery: do not retry the same Bootstrap. The predicted TSEA address is poisoned by the wrong pool. Re-simulate the frozen script from the new deployer nonce. On the fork, that recovery broadcast succeeded with a new Bootstrap `0x305F4c1F035066c47A0f1fD76468e2942BB930B9` and a new TSEA `0x36077105334E8700E407d05F0C9b4A71DE61faFF`. The unused first Bootstrap and helper stayed inert.

If tx 3 fails for a transient reason and no pool exists yet, retrying tx 3 against the same Bootstrap is enough, because the failed call rolls back `done`.

Use a private / MEV-protected RPC for any real broadcast. Do not reuse the deployer key concurrently.

## BSC testnet (chain 97)

### Official addresses

Checked 1 January 2027 against [PancakeSwap v3 addresses](https://developer.pancakeswap.finance/contracts/v3/addresses) and the BNB Chain WBNB note ([What is wBNB?](https://www.bnbchain.org/en/blog/what-is-wbnb)).

| Item | BSC testnet | Same as mainnet? |
|---|---|---|
| Chain ID | 97 | no (mainnet 56) |
| WBNB | `0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd` | no |
| PancakeV3Factory | `0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865` | yes |
| SwapRouter v3 | `0x1b81D678ffb9C0263b24A97847620C99d213eB14` | yes |
| NonfungiblePositionManager | `0x427bF5b37357632377eCbEC9de3626C71A5396c1` | no |
| SmartRouter (do not use) | `0x9a489505a00cE272eAa5e07Dba6491314CaE3796` | no |

On-chain wiring on `https://bsc-testnet-dataseed.bnbchain.org`:

- Factory, SwapRouter, testnet NPM and testnet WBNB all have code.
- `SwapRouter.factory()` / `NPM.factory()` equal the factory above.
- `SwapRouter.WETH9()` / `NPM.WETH9()` equal testnet WBNB.
- `feeAmountTickSpacing(2500) == 50`.
- SwapRouter bytecode contains selector `63db3e2198` (`exactOutputSingle` with deadline).
- Mainnet WBNB and mainnet NPM addresses also have unrelated code on testnet; they are the wrong contracts.

PancakeSwap v3 and WBNB exist on testnet. A chain-97 rehearsal is possible.

### Why the frozen script cannot run on testnet

The audited script reverted `WrongChain(97)` when pointed at the testnet RPC. Even if that check were removed, `DeployLib.validateConfig` requires mainnet WBNB and NPM. Editing those files would leave the frozen audit candidate.

The rehearsal therefore uses new files outside the audit scope:

- `script/rehearsal/NetworkConfig.sol`
- `script/rehearsal/TestnetDeploy.s.sol`
- `test/rehearsal/NetworkConfig.t.sol`

The wrapper reuses `DeployLib` prediction, range, strike, `validateShape`, `requirePoolAbsent`, `verifyDeployment` and the record JSON. It pins the testnet WBNB / NPM / SmartRouter and still uses the frozen ticks, strike and engine parameters. Mainnet remains `script/Deploy.s.sol` only.

If a later audit wants the frozen script itself to support chain 97, the minimal change would be: accept chain 97, select the testnet WBNB and NPM, reject the testnet SmartRouter, and keep mainnet as the default. That change was not made.

### Testnet simulation

No `--broadcast` was used.

```bash
export TIDESEAL_OPS_VAULT=0x...
export TIDESEAL_BOUNTY_VAULT=0x...
export TIDESEAL_COMMUNITY_VAULT=0x...
export TIDESEAL_FOUNDER=0x...
export DEPLOYER=0x...   # public address of the throwaway testnet deployer
export BSC_TESTNET_RPC=https://bsc-testnet-dataseed.bnbchain.org

# frozen script: expected failure
forge script script/Deploy.s.sol:Deploy --rpc-url $BSC_TESTNET_RPC --sender $DEPLOYER
# observed: WrongChain(97)

# rehearsal wrapper simulation
forge script script/rehearsal/TestnetDeploy.s.sol:TestnetDeploy \
  --rpc-url $BSC_TESTNET_RPC --sender $DEPLOYER
```

Simulation result on 1 January 2027, using the anvil default address only as `--sender` (that address is not a recommended testnet deployer; it had nonce 20766 and 0 tBNB):

- Script ran successfully on chain 97.
- Predicted Bootstrap `0x58eaa5F9A961C7d98b2EA5D6A7d69C4d15994Fb0`
- Predicted TSEA `0x0f3d995055Eda4b3E33798178087A124a74699Eb` (token0)
- Simulated pool `0xA95C85b61E3e000560B2875c7AbadE362Eb3D5aB`, tokenId `46042`
- Strike, ticks and fee tier matched the frozen mainnet parameters
- Forge estimated 23,241,999 gas for the three transactions

A real testnet broadcast must be re-simulated from the founder's own throwaway deployer address and its live nonce. Predicted addresses will differ.

### Real chain-97 testnet deploy (2027-01-01)

A real chain-97 testnet deploy was done on 2027-01-01. This is testnet only, not mainnet, and it does not close Gate 0.

- TSEA: `0xa35FF33c514eD95738F3931d5C68b4c7476F037d`
- Bootstrap: `0x603BbA0406543C83f0c6F5595852C39A77066EB7`
- Pool: `0x4c182A89e832B3775B533D9D74E05a754fB748CF`
- tx3: `0xf62a23a5ec052da4fa6c4a739e22046d4b200f687dd3f7b7aa8fbf4ed3ee93ff`

### What the founder must do for a real testnet broadcast

This repository still must not broadcast to a public network from Codespaces or from a shared agent. When the founder chooses to broadcast on chain 97:

1. Create a throwaway EOA used only on BSC testnet. Never reuse a mainnet key, Safe signer, or keeper key.
2. Fund it with tBNB. Live testnet gas price during this rehearsal was `100000000` wei (0.1 gwei). Using the fork receipt total of 16,525,350 gas, the three successful transactions cost about **0.00166 tBNB**. Using Forge's 23,241,999 estimate, about **0.00233 tBNB**. Fund at least **0.05 tBNB** so a failed tx 3, a retry, and a later `FeeVault.collect()` still fit. The official faucet currently allows 0.3 tBNB per day.
3. Set the four public vault/founder addresses. Testnet Safes are optional for a wiring rehearsal; they must still be distinct nonzero addresses, and none of the vaults may equal the deployer.
4. Simulate first, with no broadcast:

```bash
forge script script/rehearsal/TestnetDeploy.s.sol:TestnetDeploy \
  --rpc-url $BSC_TESTNET_RPC --sender $DEPLOYER
```

5. Broadcast only from the founder's own machine, with the throwaway key supplied through the environment or a Foundry keystore. Do not commit the key, put it in `.env`, or paste it into chat. Example with an env var that the shell already holds:

```bash
# TIDESEAL_TESTNET_KEY must already be exported in this shell; do not echo it
forge script script/rehearsal/TestnetDeploy.s.sol:TestnetDeploy \
  --rpc-url $BSC_TESTNET_RPC \
  --sender $DEPLOYER \
  --private-key "$TIDESEAL_TESTNET_KEY" \
  --broadcast --slow
```

`--private-key` is the least preferred Foundry option. A keystore account is better if the founder can create one:

```bash
forge script script/rehearsal/TestnetDeploy.s.sol:TestnetDeploy \
  --rpc-url $BSC_TESTNET_RPC \
  --account tideseal-testnet-throwaway \
  --sender $DEPLOYER \
  --broadcast --slow
```

6. After confirmation, run the wrapper `verify(...)` against chain 97. Do not use `script/Deploy.s.sol:verify` on testnet; that function also requires chain 56 and mainnet externals.
7. Treat any chain-97 deployment as a rehearsal or audit-challenge artifact. It is not the mainnet launch. Mainnet still uses the frozen `script/Deploy.s.sol` after Gate 0.

## Findings

No bug was found in the frozen deploy script that blocked the local-fork broadcast. The three transactions landed, predicted addresses matched, and `verify(...)` passed.

Documented limitations and operational findings:

1. **Chain 97 is refused by the audited script** (`WrongChain(97)`). Testnet needs the out-of-scope wrapper, or a later audited change. This is current mainnet-only design, not a silent fix.
2. **The three transactions are not atomic as a group.** Partial success leaves an unused Bootstrap and possibly an unused helper. `Bootstrap.deploy` rolls back on failure.
3. **A pool front-run between tx 2 and tx 3 poisons the predicted TSEA address.** Recovery is a new nonce and a new TSEA, not a retry of the same Bootstrap.
4. **`forge script --broadcast` will not send a tx 3 that fails simulation.** A raw send can still revert on-chain and consume nonce and gas.
5. **Re-running the frozen script after a partial deploy starts a new CREATE sequence.** It does not resume the unused Bootstrap.
6. **Public BSC dataseed RPCs are not archive nodes.** Fork rehearsal of later calls such as `collect()` needs an archive-capable RPC.
7. **`verify(...)` still uses `bootstrap.deployer()`** rather than an independent expected deployer, as the frozen script comments already note.

## Open issues

- Gate 0 remains open. Independent audit is pending. This rehearsal used placeholder vaults, not the published Safes or the intended hardware-wallet deployer.
- A real chain-97 testnet deploy was done on 2027-01-01 (TSEA `0xa35FF33c514eD95738F3931d5C68b4c7476F037d`, Bootstrap `0x603BbA0406543C83f0c6F5595852C39A77066EB7`, pool `0x4c182A89e832B3775B533D9D74E05a754fB748CF`, tx3 `0xf62a23a5ec052da4fa6c4a739e22046d4b200f687dd3f7b7aa8fbf4ed3ee93ff`). That deploy is testnet only, not mainnet.
- Oracle cardinality growth was not part of this rehearsal.
- A later chain-97 broadcast, if needed for an audit-challenge application, still requires the founder's throwaway key, tBNB, and a fresh simulation from that address.
