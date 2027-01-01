# Contributing

Thanks for helping improve TIDESEAL. This repository holds the Solidity contracts, tests, deploy scripts, and public docs.

**Status:** not independently audited, not deployed, and there is no token or presale. Do not describe the project as audited, live, listed, or partnered.

## Setup

Use Foundry **v1.11.0**, Solidity **0.8.30**, optimizer 200, `via_ir = true`, and EVM `cancun` (`foundry.toml`).

```bash
git clone --recurse-submodules https://github.com/tideseal/contracts.git
cd contracts
foundryup --install v1.11.0
forge --version   # expect 1.11.0
forge build
```

GitHub Codespaces can use the pinned toolchain in `.devcontainer/`. Mainnet keys never go into Codespaces or this repository.

## Build, test, coverage

```bash
forge fmt --check
forge build --sizes
forge test
forge coverage --keep-optimizer --skip "test/fork/**" --report summary
forge test --gas-report --skip "test/fork/**"
```

BSC fork tests stay skipped unless `RUN_FORK_TESTS` is set:

```bash
RUN_FORK_TESTS=1 BSC_RPC_URL=<archive-capable BSC RPC> \
  forge test --match-path "test/fork/*" -vv
```

CI runs the same unit/invariant suite on every pull request and on pushes to `main`. Fork tests run in CI only when a `BSC_RPC_URL` secret is configured.

## Code style

- Format Solidity with `forge fmt` (`line_length = 120` in `foundry.toml`).
- Keep NatSpec on public functions. Do not reformat unrelated files in the same pull request.
- Match existing test layout: unit tests in `test/`, invariants in `test/invariant/`, fork tests in `test/fork/`.

## Frozen audit scope

The independent-review candidate is commit [`fe5f56d`](https://github.com/tideseal/contracts/commit/fe5f56d). Normal pull requests must **not** edit:

- anything under `src/`
- `script/Deploy.s.sol`
- `script/DeployLib.sol`

Fixes to that scope belong on a separate branch for a later review scope. Docs, tests, CI, and tooling may change when they do not alter frozen contract or deploy-script behaviour.

## Commits and pull requests

1. Open an issue first for non-trivial work.
2. Use a focused branch and one change per pull request.
3. Write a clear commit subject (`docs:`, `test:`, `ci:`) and explain what you verified.
4. Fill in the pull request checklist: tests, format, no audit-scope edits, no secrets.
5. Do not commit private keys, seed phrases, `.env` files, or RPC credentials.

## Security issues

Do **not** open a public issue for an exploitable or sensitive bug. Use GitHub private vulnerability reporting (**Security → Report a vulnerability**) and follow [`SECURITY.md`](SECURITY.md) and [`docs/SECURITY.md`](docs/SECURITY.md).

Non-sensitive review notes can go through the review-finding issue template and should mention the commit you reviewed. The current call for independent review is [issue #9](https://github.com/tideseal/contracts/issues/9).

## License

MIT for project files, except `src/libraries/TickMath.sol`, which is GPL-2.0-or-later. By contributing, you agree your work is provided under the applicable license.
