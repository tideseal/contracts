# Official Safe 1.5.0 runtime bytecode

These hex files are the runtime bytecode of the canonical Safe 1.5.0 contracts deployed on BNB Chain (chain id 56). Local FounderGuard tests etch this bytecode so CI can exercise the official Safe singleton, proxy factory, fallback handler, and MultiSend libraries without a fork.

| File | Contract | Address | Runtime keccak256 |
|---|---|---|---|
| `SafeL2.runtime.hex` | SafeL2 1.5.0 | `0xEdd160fEBBD92E350D4D398fb636302fccd67C7e` | `0x180193227186ccb85316c94db1f0d156ed932b14712cfaac78901899178572dc` |
| `Safe.runtime.hex` | Safe 1.5.0 | `0xFf51A5898e281Db6DfC7855790607438dF2ca44b` | `0xdda019cbd7c867a533a2a86e5c53434fdc50b13122b5a5ddb4a8df61b31c20f2` |
| `SafeProxyFactory.runtime.hex` | SafeProxyFactory 1.5.0 | `0x14F2982D601c9458F93bd70B218933A6f8165e7b` | `0x967dae4cda22b0c9ef7f31b010bdc1ceb0af9904b0c3dc060b5302e4c18a4529` |
| `CompatibilityFallbackHandler.runtime.hex` | CompatibilityFallbackHandler 1.5.0 | `0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4` | `0x3c6a85bcf7b563daa624b884b4e9a1b9fa5371edde7be945d998071a48f28bbc` |
| `MultiSendCallOnly.runtime.hex` | MultiSendCallOnly 1.5.0 | `0xA83c336B20401Af773B6219BA5027174338D1836` | `0xcdbdcec38d2f1c7d961b0029ff8416b7e86e9974d6f0e9c9580c7d17fcfb6663` |
| `MultiSend.runtime.hex` | MultiSend 1.5.0 | `0x218543288004CD07832472D464648173c77D7eB7` | `0xca1147a12963172a93910c5cb2bfa5ad0e941c7f03fc7eb017dd06a8ea4e5604` |

Fetched from `https://bsc-dataseed.binance.org` on 1 January 2027. Fork tests use the live contracts at these addresses instead of the fixtures.
