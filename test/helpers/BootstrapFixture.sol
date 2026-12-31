// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../../src/BurnEngineDeployer.sol";
import {TickMath} from "../../src/libraries/TickMath.sol";
import {MockWETH} from "../mocks/MockWETH.sol";
import {MockSwapRouter} from "../mocks/MockSwapRouter.sol";
import {MockBootstrapNPM} from "../mocks/MockBootstrapNPM.sol";

/// @dev Shared local Bootstrap fixture for unit and invariant tests: mock WBNB, mock NPM+pool,
///      mock swap router, real Bootstrap + BurnEngineDeployer, and the spec v1.5 config builder.
///      Fork tests still deploy the real PancakeSwap v3 contracts (test/fork/*).
abstract contract BootstrapFixture is Test {
    uint256 internal constant START = 1_000_000;
    uint256 internal constant EPOCH = 7 days;
    uint256 internal constant TWAP_WINDOW = 3600;
    uint256 internal constant MAX_DELAY = 1800;
    uint256 internal constant MIN_SPEND = 0.05 ether;
    uint256 internal constant SPEND_BPS = 2500;
    uint256 internal constant MAX_SPEND = 2 ether;
    uint256 internal constant MAX_BUY = 5_000_000e18;
    uint256 internal constant SLIPPAGE_BPS = 150;
    int256 internal constant RISE_TICKS = 487;
    uint256 internal constant DEADLINE = 300;
    uint256 internal constant STRIKE = 108_751_725_172;

    MockWETH internal wbnb;
    MockBootstrapNPM internal npm;
    MockSwapRouter internal swapRouter;
    Bootstrap internal bootstrap;
    BurnEngineDeployer internal engineDeployer;

    address internal ops;
    address internal bounty;
    address internal community;
    address internal founder;

    function _setUpBootstrapFixture() internal {
        vm.warp(START);
        vm.deal(address(this), 100 ether);

        wbnb = new MockWETH();
        npm = new MockBootstrapNPM();
        bootstrap = new Bootstrap();
        address predictedTsea = vm.computeCreateAddress(address(bootstrap), 1);
        swapRouter = new MockSwapRouter(address(wbnb), predictedTsea);
        engineDeployer = new BurnEngineDeployer(address(bootstrap));

        ops = makeAddr("ops");
        bounty = makeAddr("bounty");
        community = makeAddr("community");
        founder = makeAddr("founder");

        // Real PancakeSwap single-sided mint leaves a few wei of TSEA dust in Bootstrap (921 wei on
        // the BSC fork run); local tests use the same magnitude and let individual tests override it.
        npm.setDust(921);
    }

    /// @dev Builds a valid DeployConfig whose sqrtPriceX96 maps exactly to `expectedTick`.
    function _cfgFor(int24 expectedTick, int24 tickLower, int24 tickUpper)
        internal
        view
        returns (Bootstrap.DeployConfig memory cfg)
    {
        cfg = Bootstrap.DeployConfig({
            wbnb: address(wbnb),
            npm: address(npm),
            swapRouter: address(swapRouter),
            burnEngineDeployer: address(engineDeployer),
            opsVault: ops,
            bountyVault: bounty,
            communityVault: community,
            founder: founder,
            strikePerTokenWei: STRIKE,
            sqrtPriceX96: TickMath.getSqrtRatioAtTick(expectedTick),
            expectedTick: expectedTick,
            tickLower: tickLower,
            tickUpper: tickUpper,
            epochDuration: EPOCH,
            twapWindow: TWAP_WINDOW,
            maxSettleDelay: MAX_DELAY,
            minSpend: MIN_SPEND,
            spendBps: SPEND_BPS,
            maxSpendPerEpoch: MAX_SPEND,
            maxBuyPerEpoch: MAX_BUY,
            maxSlippageBps: SLIPPAGE_BPS,
            maxTwapRiseTicks: RISE_TICKS,
            deadlineWindow: DEADLINE
        });
    }

    /// @dev Spec v1.5 deployment example (BNB $458, founder-approved $10B upper FDV target):
    ///      token0 ticks -160350..-38250 with expectedTick at tickLower, token1 ticks 38250..160350
    ///      with expectedTick at tickUpper. Which one applies depends on the predicted TSEA address vs
    ///      WBNB, exactly like the real Bootstrap.
    function _specCfg() internal view returns (Bootstrap.DeployConfig memory) {
        address predictedTsea = vm.computeCreateAddress(address(bootstrap), 1);
        if (predictedTsea < address(wbnb)) {
            return _cfgFor(int24(-160350), int24(-160350), int24(-38250));
        }
        return _cfgFor(int24(160350), int24(38250), int24(160350));
    }
}
