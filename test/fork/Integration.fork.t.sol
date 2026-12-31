// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TSEA} from "../../src/TSEA.sol";
import {Bootstrap} from "../../src/Bootstrap.sol";
import {BurnEngineDeployer} from "../../src/BurnEngineDeployer.sol";
import {FeeRouter} from "../../src/FeeRouter.sol";
import {FeeVault} from "../../src/FeeVault.sol";
import {FounderPool} from "../../src/FounderPool.sol";
import {FounderLock} from "../../src/FounderLock.sol";
import {BurnEngine} from "../../src/BurnEngine.sol";
import {TickMath} from "../../src/libraries/TickMath.sol";
import {IPancakeV3Pool, ISwapRouter, IWETH9} from "../../src/interfaces/IPancakeV3.sol";

/// @notice BSC fork integration tests: real Bootstrap -> FeeVault -> FeeRouter -> BurnEngine -> FounderPool
///         -> FounderLock against PancakeSwap v3 pool, NPM, and SwapRouter.
/// @dev Run with any archive-capable BSC RPC (bsc-rpc.publicnode.com returned Cloudflare 403 on 31 Dec 2026;
///      the last recorded fork pass used https://bsc-dataseed.binance.org):
///      RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org \
///        forge test --match-path "test/fork/Integration.fork.t.sol" -vv
contract IntegrationForkTest is Test {
    address internal constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address internal constant NPM = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
    address internal constant SWAP_ROUTER = 0x1b81D678ffb9C0263b24A97847620C99d213eB14;

    struct Deployment {
        TSEA tsea;
        FeeRouter feeRouter;
        FeeVault feeVault;
        FounderPool founderPool;
        FounderLock founderLock;
        BurnEngine engine;
        address pool;
        bool tokenIsToken0;
    }

    function _deployOnFork() internal returns (Deployment memory d) {
        vm.createSelectFork(vm.envString("BSC_RPC_URL"));
        vm.deal(address(this), 1000 ether);

        address founder = makeAddr("founder");
        address ops = makeAddr("ops");
        address bounty = makeAddr("bounty");
        address community = makeAddr("community");

        Bootstrap bootstrap = new Bootstrap();
        BurnEngineDeployer deployer = new BurnEngineDeployer(address(bootstrap));

        address tseaAddr = vm.computeCreateAddress(address(bootstrap), 1);
        bool tokenIsToken0 = tseaAddr < WBNB;
        // Spec v1.5: FDV $50k target at BNB $458 -> effective $49,808.29; active upper FDV target $10B
        // (effective $9,994,754,659.87; founder-approved 1 Jan 2027).
        int24 tickLower = tokenIsToken0 ? int24(-160350) : int24(38250);
        int24 tickUpper = tokenIsToken0 ? int24(-38250) : int24(160350);
        int24 expectedTick = tokenIsToken0 ? tickLower : tickUpper;
        uint160 sqrtPriceX96 = TickMath.getSqrtRatioAtTick(expectedTick);

        Bootstrap.DeployConfig memory cfg = Bootstrap.DeployConfig({
            wbnb: WBNB,
            npm: NPM,
            swapRouter: SWAP_ROUTER,
            burnEngineDeployer: address(deployer),
            opsVault: ops,
            bountyVault: bounty,
            communityVault: community,
            founder: founder,
            strikePerTokenWei: 108_751_725_172,
            sqrtPriceX96: sqrtPriceX96,
            expectedTick: expectedTick,
            tickLower: tickLower,
            tickUpper: tickUpper,
            epochDuration: 7 days,
            twapWindow: 3600,
            maxSettleDelay: 1800,
            minSpend: 0.05 ether,
            spendBps: 2500,
            maxSpendPerEpoch: 2 ether,
            maxBuyPerEpoch: 5_000_000e18,
            maxSlippageBps: 150,
            maxTwapRiseTicks: 487,
            deadlineWindow: 300
        });
        bootstrap.deploy(cfg);

        d = Deployment({
            tsea: TSEA(bootstrap.tsea()),
            feeRouter: FeeRouter(bootstrap.feeRouter()),
            feeVault: FeeVault(bootstrap.feeVault()),
            founderPool: FounderPool(bootstrap.founderPool()),
            founderLock: FounderLock(bootstrap.founderLock()),
            engine: BurnEngine(bootstrap.burnEngine()),
            pool: bootstrap.pool(),
            tokenIsToken0: tokenIsToken0
        });
    }

    function _fundEngine(address engine, uint256 amount) internal {
        IWETH9(WBNB).deposit{value: amount}();
        IERC20(WBNB).transfer(engine, amount);
    }

    function _swapWbnbForTsea(address tsea, uint256 amountIn) internal returns (uint256 out) {
        IWETH9(WBNB).deposit{value: amountIn}();
        IERC20(WBNB).approve(SWAP_ROUTER, type(uint256).max);
        out = ISwapRouter(SWAP_ROUTER)
            .exactInputSingle(
                ISwapRouter.ExactInputSingleParams({
                    tokenIn: WBNB,
                    tokenOut: tsea,
                    fee: 2500,
                    recipient: address(this),
                    deadline: block.timestamp,
                    amountIn: amountIn,
                    amountOutMinimum: 0,
                    sqrtPriceLimitX96: 0
                })
            );
    }

    /// @notice Real fee accrual: swap -> FeeVault.collect() -> FeeRouter split -> BurnEngine reservoir,
    ///         then settle at month 37 / epoch 159 and verify the buyback + S5-flex sync + BP1 accounting.
    function test_ForkFeeFlowAndSettleBuyback() public {
        if (!vm.envOr("RUN_FORK_TESTS", false)) {
            vm.skip(true);
            return;
        }
        Deployment memory d = _deployOnFork();
        uint256 launch = d.founderPool.launchTime();
        uint256 preSupply = d.tsea.totalSupply();
        uint256 prePoolBalance = d.tsea.balanceOf(address(d.founderPool));
        assertEq(prePoolBalance, 40_000_000e18, "FounderPool starts with 4%");

        // 140 WBNB -> TSEA generates ~0.238 WBNB of LP fees: 0.25% pool fee * 68% LP share.
        // (Pancake v3 keeps the other 32% as protocol fee, matching the spec's 0.17% effective fee.)
        uint256 tseaOut = _swapWbnbForTsea(address(d.tsea), 140 ether);
        assertGt(tseaOut, 0, "swap produced TSEA");

        address ops = d.feeRouter.opsVault();
        address bounty = d.feeRouter.bountyVault();
        address community = d.feeRouter.communityVault();
        assertEq(address(d.engine.WBNB()), WBNB);
        assertEq(address(d.engine.pool()), d.pool);

        d.feeVault.collect();

        uint256 engineFee = IERC20(WBNB).balanceOf(address(d.engine));
        uint256 opsFee = IERC20(WBNB).balanceOf(ops);
        uint256 bountyFee = IERC20(WBNB).balanceOf(bounty);
        uint256 communityFee = IERC20(WBNB).balanceOf(community);
        uint256 totalFee = engineFee + opsFee + bountyFee + communityFee;
        assertGt(totalFee, 0.2 ether, "LP fees should exceed 0.2 WBNB");
        assertEq(opsFee, totalFee * 500 / 10_000, "ops 5%");
        assertEq(bountyFee, totalFee * 300 / 10_000, "bounty 3%");
        assertEq(communityFee, totalFee * 200 / 10_000, "community 2%");
        assertEq(engineFee, totalFee - opsFee - bountyFee - communityFee, "engine gets the rest");
        assertGt(engineFee, 0.2 ether, "reservoir above 0.2 WBNB so 25% clears minSpend");

        // Month 37, epoch 159 (1113 days after launch), 600s into the 30-minute window. Month 37 is the
        // first Commitment vesting month under S5-flex (36-month cliff), so settlement exercises sync + BP1.
        vm.warp(launch + 159 * 7 days + 600);
        assertEq(d.founderPool.month(), 37, "month 37");

        uint256 reservoirBefore = IERC20(WBNB).balanceOf(address(d.engine));
        vm.recordLogs();
        d.engine.settleEpoch();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 bought;
        uint256 x;
        uint256 xT;
        uint256 xK;
        uint256 spent;
        uint256 burnEngineBurned;
        uint256 burnSupplyBefore;
        bool foundEpochSettled;
        bool foundFounderBurn;

        bytes32 epochTopic = keccak256("EpochSettled(uint256,int24,uint256,uint256,uint256)");
        bytes32 burnTopic = keccak256("FounderPoolBurn(uint256,uint256,uint256,uint256,uint256,uint256,uint256)");

        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] == epochTopic) {
                (int24 meanTick, uint256 spentWbnb, uint256 tseaBurned, uint256 supplyBefore) =
                    abi.decode(logs[i].data, (int24, uint256, uint256, uint256));
                meanTick;
                assertEq(logs[i].topics[1], bytes32(uint256(159)), "epoch 159");
                assertEq(supplyBefore, preSupply, "supplyBefore captured pre-burn");
                bought = tseaBurned;
                spent = spentWbnb;
                foundEpochSettled = true;
            }
            if (logs[i].topics[0] == burnTopic) {
                (
                    uint256 engineBurned,
                    uint256 supplyBefore,
                    uint256 totalBurned,
                    uint256 redeemBurned,
                    uint256 commitmentBurned,,
                ) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256, uint256, uint256));
                // BurnEngine emits EpochSettled after calling FounderPool, so compare after the loop.
                burnEngineBurned = engineBurned;
                burnSupplyBefore = supplyBefore;
                x = totalBurned;
                xT = redeemBurned;
                xK = commitmentBurned;
                foundFounderBurn = true;
            }
        }
        assertTrue(foundEpochSettled, "EpochSettled emitted");
        assertTrue(foundFounderBurn, "FounderPoolBurn emitted");
        assertEq(burnEngineBurned, bought, "FounderPool sees the engine burn");
        assertEq(burnSupplyBefore, preSupply, "FounderPool supplyBefore");

        // S5-flex sync at month 37 moved the first Commitment tranche (35M / 60) into FounderLock.
        uint256 tranche = uint256(35_000_000e18) / 60;
        assertEq(tranche, 583_333_333_333_333_333_333_333, "first tranche");
        assertEq(d.founderPool.lastVestMonth(), 37, "synced through month 37");
        assertEq(d.founderLock.commitmentVested(), tranche, "commitment vested month 37");
        assertEq(d.tsea.balanceOf(address(d.founderLock)), tranche, "FounderLock holds tranche");

        // BP1 math from state after sync, before the FounderPool burn.
        uint256 t0 = 5_000_000e18;
        uint256 k0 = 35_000_000e18 - tranche;
        uint256 p0 = t0 + k0;
        uint256 expectedX = (p0 * bought) / (preSupply - p0);
        uint256 expectedXT = (expectedX * t0) / p0;
        assertEq(x, expectedX, "BP1 total burn");
        assertEq(xT, expectedXT, "BP1 redeem share");
        assertEq(xK, expectedX - expectedXT, "BP1 commitment share");
        assertEq(d.founderPool.redeemRemaining(), t0 - xT, "redeemRemaining");
        assertEq(d.founderPool.commitmentUnvested(), k0 - xK, "commitmentUnvested");
        assertEq(
            d.tsea.balanceOf(address(d.founderPool)),
            d.founderPool.redeemRemaining() + d.founderPool.commitmentUnvested(),
            "FounderPool balance invariant"
        );
        assertEq(d.tsea.totalSupply(), preSupply - bought - x, "total supply after both burns");

        // Engine state and reservoir after real exactOutputSingle swap.
        assertEq(d.engine.lastFinalizedEpoch(), 159, "epoch finalized");
        assertTrue(d.engine.lastTwapSet(), "TWAP baseline set");
        assertGt(bought, 0, "bought TSEA");
        assertGt(spent, 0, "spent WBNB");
        assertLe(spent, reservoirBefore * 2500 / 10_000, "spend <= 25% of reservoir");
        assertEq(IERC20(WBNB).balanceOf(address(d.engine)), reservoirBefore - spent, "reservoir decreased by spend");

        // S5-flex tail: all remaining (post-BP1) Commitment vests by month 96 and is claimable by the founder.
        vm.warp(launch + 96 * 30 days);
        d.founderPool.sync();
        uint256 survivingCommitment = 35_000_000e18 - xK;
        assertEq(d.founderPool.lastVestMonth(), 96, "commitment vest end");
        assertEq(d.founderPool.commitmentUnvested(), 0, "K fully vested by month 96");
        assertEq(d.founderLock.commitmentVested(), survivingCommitment, "all remaining K vested");
        assertEq(d.founderLock.claimableCommitment(), survivingCommitment, "claimable after cliff");
        vm.prank(d.founderPool.founder());
        d.founderLock.claimCommitment();
        assertEq(d.tsea.balanceOf(d.founderPool.founder()), survivingCommitment, "founder received Commitment");
    }

    /// @notice Below minSpend is a no-op; after topping up the reservoir, the same epoch settles.
    function test_ForkBelowMinSpendWaitsThenSettles() public {
        if (!vm.envOr("RUN_FORK_TESTS", false)) {
            vm.skip(true);
            return;
        }
        Deployment memory d = _deployOnFork();
        uint256 launch = d.founderPool.launchTime();
        _fundEngine(address(d.engine), 0.1 ether); // 25% = 0.025 < 0.05
        vm.warp(launch + 7 days + 600);

        uint256 supplyBefore = d.tsea.totalSupply();
        d.engine.settleEpoch();
        assertEq(d.engine.lastFinalizedEpoch(), 0, "below minSpend leaves epoch unfinalized");
        assertFalse(d.engine.lastTwapSet(), "no TWAP baseline");
        assertEq(d.tsea.totalSupply(), supplyBefore, "no burn");
        assertEq(IERC20(WBNB).balanceOf(address(d.engine)), 0.1 ether, "reservoir untouched");

        _fundEngine(address(d.engine), 0.2 ether); // 0.3 * 25% = 0.075 >= 0.05
        d.engine.settleEpoch();
        assertEq(d.engine.lastFinalizedEpoch(), 1, "retry settles epoch 1");
        assertTrue(d.engine.lastTwapSet(), "TWAP baseline set");
        assertLt(d.tsea.totalSupply(), supplyBefore, "TSEA burned");
    }

    /// @notice Circuit breaker: after a real TSEA price rise > 487 ticks, epoch 2 is skipped.
    function test_ForkCircuitBreakerSkipsAfterRise() public {
        if (!vm.envOr("RUN_FORK_TESTS", false)) {
            vm.skip(true);
            return;
        }
        Deployment memory d = _deployOnFork();
        uint256 launch = d.founderPool.launchTime();
        _fundEngine(address(d.engine), 0.5 ether);
        vm.warp(launch + 7 days + 600);
        d.engine.settleEpoch();
        assertEq(d.engine.lastFinalizedEpoch(), 1);
        int256 tseaTick1 = d.engine.lastTseaTick();
        uint256 reservoirAfter1 = IERC20(WBNB).balanceOf(address(d.engine));
        uint256 supplyAfter1 = d.tsea.totalSupply();

        // Large WBNB -> TSEA buy raises TSEA's price well above 5% in the pool.
        uint256 boughtTsea = _swapWbnbForTsea(address(d.tsea), 60 ether);
        assertGt(boughtTsea, 0, "price-moving swap executed");

        vm.warp(launch + 14 days + 600);
        d.engine.settleEpoch();
        assertEq(d.engine.lastFinalizedEpoch(), 2, "epoch 2 finalized as skipped");
        assertTrue(d.engine.lastTwapSet(), "baseline remains set");
        assertGt(d.engine.lastTseaTick(), tseaTick1 + 487, "TSEA TWAP rose more than 487 ticks");
        assertEq(IERC20(WBNB).balanceOf(address(d.engine)), reservoirAfter1, "reservoir untouched on skip");
        assertEq(d.tsea.totalSupply(), supplyAfter1, "no extra burn on skip");
    }
}
