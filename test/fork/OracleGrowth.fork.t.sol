// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPancakeV3Pool, ISwapRouter, IWETH9} from "../../src/interfaces/IPancakeV3.sol";

/// @notice Fork test: grow a real PancakeSwap v3 pool's oracle in 500-slot chunks, then swap on it
///         and read a 1-hour TWAP via observe().
/// @dev Full 16,000 growth takes 32 chunks of 500. On a remote fork, revm fetches every untouched
///      storage slot over RPC, so running all 32 chunks is an RPC latency test rather than a gas
///      test. This runs 2 chunks (500 slots + 1 slot) to prove the mechanism and measure the
///      500-slot gas; the keeper dry-run on the same pool estimates 11,240,932 gas for a 500-slot
///      chunk and 359,709,824 gas for all 32 chunks to 16,000.
///      Run with any archive-capable BSC RPC (bsc-rpc.publicnode.com returned Cloudflare 403 on 31 Dec 2026;
///      the last recorded fork pass used https://bsc-dataseed.binance.org):
///      RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org \
///        forge test --match-path "test/fork/OracleGrowth.fork.t.sol" -vv
contract OracleGrowthForkTest is Test {
    address internal constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address internal constant BUSD = 0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56;
    address internal constant POOL = 0x1c79d6599A5ff35922b2AEd8D2A2eACbC77ebd44;
    address internal constant SWAP_ROUTER = 0x1b81D678ffb9C0263b24A97847620C99d213eB14;

    uint16 internal constant TARGET = 502;
    uint16 internal constant CHUNK = 500;

    function test_ForkChunkedOracleGrowthAndObserve() public {
        if (!vm.envOr("RUN_FORK_TESTS", false)) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(vm.envString("BSC_RPC_URL"));
        vm.deal(address(this), 10 ether);

        IPancakeV3Pool pool = IPancakeV3Pool(POOL);
        (,, uint16 obsIdx0, uint16 card0, uint16 startNext,,) = pool.slot0();
        obsIdx0;
        card0;
        require(startNext < TARGET, "test pool is already at or above target cardinality");

        uint256 calls;
        uint256 totalGas;
        uint256 firstChunkGas;
        uint256 lastChunkGas;
        uint16 current = startNext;

        while (current < TARGET) {
            uint16 next = current + CHUNK > TARGET ? TARGET : current + CHUNK;
            uint256 gasBefore = gasleft();
            pool.increaseObservationCardinalityNext(next);
            uint256 used = gasBefore - gasleft();
            totalGas += used;
            calls++;
            if (calls == 1) firstChunkGas = used;
            lastChunkGas = used;
            current = next;
        }

        emit log_named_uint("chunks", calls);
        emit log_named_uint("first chunk gas", firstChunkGas);
        emit log_named_uint("last chunk gas", lastChunkGas);
        emit log_named_uint("total gas", totalGas);

        (,,, uint16 cardBeforeSwap, uint16 cardNext,,) = pool.slot0();
        assertEq(cardNext, TARGET, "cardinalityNext should reach the chunked target");
        assertEq(cardBeforeSwap, 1, "actual cardinality stays 1 until the next oracle write");
        assertEq(calls, (uint256(TARGET) - startNext + CHUNK - 1) / CHUNK, "chunk count");

        // First swap after growth bumps observationCardinality from 1 to the grown target.
        IWETH9(WBNB).deposit{value: 0.02 ether}();
        IERC20(WBNB).approve(SWAP_ROUTER, type(uint256).max);
        uint256 amountOut1 = ISwapRouter(SWAP_ROUTER)
            .exactInputSingle(
                ISwapRouter.ExactInputSingleParams({
                    tokenIn: WBNB,
                    tokenOut: BUSD,
                    fee: 2500,
                    recipient: address(this),
                    deadline: block.timestamp,
                    amountIn: 0.01 ether,
                    amountOutMinimum: 0,
                    sqrtPriceLimitX96: 0
                })
            );
        assertGt(amountOut1, 0, "first swap produced BUSD");

        (,, uint16 obsIdx1, uint16 card1,,,) = pool.slot0();
        emit log_named_uint("observationIndex after swap 1", obsIdx1);
        assertEq(card1, TARGET, "actual cardinality grows to the grown target on first oracle write");
        assertEq(obsIdx1, 1, "first swap writes observation index 1");

        // One hour later, a second swap writes another observation; observe over 1 hour must work.
        vm.warp(block.timestamp + 3600);
        uint256 amountOut2 = ISwapRouter(SWAP_ROUTER)
            .exactInputSingle(
                ISwapRouter.ExactInputSingleParams({
                    tokenIn: WBNB,
                    tokenOut: BUSD,
                    fee: 2500,
                    recipient: address(this),
                    deadline: block.timestamp,
                    amountIn: 0.01 ether,
                    amountOutMinimum: 0,
                    sqrtPriceLimitX96: 0
                })
            );
        assertGt(amountOut2, 0, "second swap produced BUSD");

        (,, uint16 obsIdx2,,,,) = pool.slot0();
        assertEq(obsIdx2, 2, "second swap writes observation index 2");

        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0] = 3600;
        secondsAgos[1] = 0;
        (int56[] memory tickCumulatives,) = pool.observe(secondsAgos);
        assertEq(tickCumulatives.length, 2, "observe returns two cumulative ticks");
        emit log_named_int("tick cumulative 3600s ago", tickCumulatives[0]);
        emit log_named_int("tick cumulative now", tickCumulatives[1]);
    }
}
