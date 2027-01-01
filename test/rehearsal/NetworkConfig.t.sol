// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {DeployLib} from "../../script/DeployLib.sol";
import {RehearsalNetwork} from "../../script/rehearsal/NetworkConfig.sol";

/// @notice Pins the rehearsal-only testnet addresses and shows they are rejected by the audited mainnet validator.
contract RehearsalNetworkConfigTest is Test {
    address internal constant OPS = address(0xA11CE1);
    address internal constant BOUNTY = address(0xA11CE2);
    address internal constant COMMUNITY = address(0xA11CE3);
    address internal constant FOUNDER = address(0xA11CE4);
    address internal constant ENGINE_DEPLOYER = address(0xA11CE5);

    function test_PinnedTestnetAddressesDifferFromMainnetWhereOfficialDocsSaySo() public pure {
        assertEq(RehearsalNetwork.BSC_TESTNET_CHAIN_ID, 97);
        assertEq(RehearsalNetwork.TESTNET_WBNB, 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd);
        assertEq(RehearsalNetwork.TESTNET_NPM, 0x427bF5b37357632377eCbEC9de3626C71A5396c1);
        assertEq(RehearsalNetwork.TESTNET_PANCAKE_V3_FACTORY, DeployLib.PANCAKE_V3_FACTORY);
        assertEq(RehearsalNetwork.TESTNET_SWAP_ROUTER, DeployLib.SWAP_ROUTER);
        assertEq(RehearsalNetwork.TESTNET_SMART_ROUTER, 0x9a489505a00cE272eAa5e07Dba6491314CaE3796);
        assertTrue(RehearsalNetwork.TESTNET_WBNB != DeployLib.WBNB);
        assertTrue(RehearsalNetwork.TESTNET_NPM != DeployLib.NPM);
        assertTrue(RehearsalNetwork.TESTNET_SMART_ROUTER != DeployLib.SMART_ROUTER);
    }

    function test_TestnetConfigUsesFrozenRangeStrikeAndEngineParams() public pure {
        Bootstrap.DeployConfig memory cfg =
            RehearsalNetwork.buildTestnetConfig(true, ENGINE_DEPLOYER, OPS, BOUNTY, COMMUNITY, FOUNDER);
        RehearsalNetwork.validateTestnetConfig(cfg, true);
        assertEq(cfg.wbnb, RehearsalNetwork.TESTNET_WBNB);
        assertEq(cfg.npm, RehearsalNetwork.TESTNET_NPM);
        assertEq(cfg.swapRouter, RehearsalNetwork.TESTNET_SWAP_ROUTER);
        assertEq(cfg.tickLower, DeployLib.TOKEN0_TICK_LOWER);
        assertEq(cfg.tickUpper, DeployLib.TOKEN0_TICK_UPPER);
        assertEq(cfg.strikePerTokenWei, DeployLib.STRIKE_PER_TOKEN_WEI);
        assertEq(cfg.sqrtPriceX96, DeployLib.sqrtPriceX96For(DeployLib.TOKEN0_TICK_LOWER));
    }

    function test_AuditedValidateConfigRejectsTestnetAddresses() public {
        Bootstrap.DeployConfig memory cfg =
            RehearsalNetwork.buildTestnetConfig(true, ENGINE_DEPLOYER, OPS, BOUNTY, COMMUNITY, FOUNDER);
        RehearsalNetwork.validateTestnetConfig(cfg, true);
        Harness harness = new Harness();
        vm.expectRevert(DeployLib.WrongWbnb.selector);
        harness.validateConfig(cfg, true);
    }

    function test_TestnetValidatorRejectsMainnetWbnbAndSmartRouter() public {
        Harness harness = new Harness();
        Bootstrap.DeployConfig memory cfg =
            RehearsalNetwork.buildTestnetConfig(true, ENGINE_DEPLOYER, OPS, BOUNTY, COMMUNITY, FOUNDER);
        cfg.wbnb = DeployLib.WBNB;
        vm.expectRevert(RehearsalNetwork.WrongWbnb.selector);
        harness.validateTestnetConfig(cfg, true);

        cfg = RehearsalNetwork.buildTestnetConfig(true, ENGINE_DEPLOYER, OPS, BOUNTY, COMMUNITY, FOUNDER);
        cfg.swapRouter = RehearsalNetwork.TESTNET_SMART_ROUTER;
        vm.expectRevert(RehearsalNetwork.SmartRouterNotAllowed.selector);
        harness.validateTestnetConfig(cfg, true);
    }
}

contract Harness {
    function validateConfig(Bootstrap.DeployConfig calldata cfg, bool tokenIsToken0_) external pure {
        DeployLib.validateConfig(cfg, tokenIsToken0_);
    }

    function validateTestnetConfig(Bootstrap.DeployConfig calldata cfg, bool tokenIsToken0_) external pure {
        RehearsalNetwork.validateTestnetConfig(cfg, tokenIsToken0_);
    }
}
