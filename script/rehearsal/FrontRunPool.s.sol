// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {DeployLib} from "../DeployLib.sol";
import {INonfungiblePositionManager} from "../../src/interfaces/IPancakeV3.sol";

/// @title FrontRunPool
/// @notice Local-fork helper that pre-creates the predicted TSEA/WBNB 2500 pool at a wrong price.
/// @dev Rehearsal only. Used to show that a front-run between tx 2 and tx 3 makes `Bootstrap.deploy`
///      revert atomically. Anyone can call the real NPM; TSEA need not exist yet.
contract FrontRunPool is Script {
    error WrongChain(uint256 chainId);

    function run(address predictedTsea) external returns (address pool) {
        if (block.chainid != 56) revert WrongChain(block.chainid);
        address token0 = predictedTsea < DeployLib.WBNB ? predictedTsea : DeployLib.WBNB;
        address token1 = predictedTsea < DeployLib.WBNB ? DeployLib.WBNB : predictedTsea;
        // Wrong launch price: one tick-spacing away from the frozen token0/token1 boundary.
        bool tokenIsToken0 = predictedTsea < DeployLib.WBNB;
        int24 wrongTick = tokenIsToken0 ? DeployLib.TOKEN0_TICK_LOWER + 50 : -DeployLib.TOKEN0_TICK_LOWER - 50;
        uint160 wrongSqrt = DeployLib.sqrtPriceX96For(wrongTick);

        vm.startBroadcast();
        pool = INonfungiblePositionManager(DeployLib.NPM)
            .createAndInitializePoolIfNecessary(token0, token1, DeployLib.POOL_FEE, wrongSqrt);
        vm.stopBroadcast();
        console2.log("front-run pool", pool);
        console2.log("wrong tick", int256(wrongTick));
        console2.log("wrong sqrtPriceX96", uint256(wrongSqrt));
    }
}
