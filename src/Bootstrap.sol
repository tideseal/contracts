// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {TSEA} from "./TSEA.sol";
import {FeeVault} from "./FeeVault.sol";
import {FeeRouter} from "./FeeRouter.sol";
import {FounderPool} from "./FounderPool.sol";
import {FounderLock} from "./FounderLock.sol";
import {IBurnable} from "./interfaces/ITideseal.sol";
import {INonfungiblePositionManager, IPancakeV3Pool} from "./interfaces/IPancakeV3.sol";

interface IBurnEngineDeployer {
    function deployBurnEngine(
        address tsea,
        address wbnb,
        address pool,
        address swapRouter,
        address founderPool,
        uint256 startTime,
        uint256 epochDuration,
        uint256 twapWindow,
        uint256 maxSettleDelay,
        uint256 minSpend,
        uint256 spendBps,
        uint256 maxSpendPerEpoch,
        uint256 maxBuyPerEpoch,
        uint256 maxSlippageBps,
        int256 maxTwapRiseTicks,
        uint256 deadlineWindow,
        int24 tickLower,
        int24 tickUpper
    ) external returns (address engine);
}

/// @title Bootstrap
/// @notice One-shot, ownerless-after-use deployer for the TIDESEAL core system.
/// @dev Deployer calls deploy(config) exactly once. It:
///      1. deploys TSEA (supply minted here), FeeRouter, FounderPool, FounderLock;
///      2. creates + initializes the PancakeSwap v3 TSEA/WBNB pool at the given sqrtPrice and
///         verifies the resulting tick (oracle cardinality is grown separately after deployment:
///         PancakeSwap v3 writes every slot upfront, so 16,000 slots cannot fit in one tx);
///      3. deploys BurnEngine through the one-shot BurnEngineDeployer (pool now known);
///      4. mints one single-sided LP position (960,000,000 TSEA) with recipient = the predicted
///         FeeVault address, then deploys FeeVault with the immutable tokenId;
///      5. transfers 40,000,000 TSEA to FounderPool and burns any dust left here.
///      Child addresses come from CREATE addresses of this contract (nonces 1..5: TSEA, FeeRouter,
///      FounderPool, FounderLock, FeeVault) and the first CREATE of BurnEngineDeployer (nonce 1),
///      never CREATE2. After deploy() completes the Bootstrap has no further power; there is no
///      owner/upgrade.
contract Bootstrap {
    using SafeERC20 for IERC20;

    struct DeployConfig {
        address wbnb;
        address npm;
        address swapRouter;
        address burnEngineDeployer;
        address opsVault;
        address bountyVault;
        address communityVault;
        address founder;
        uint256 strikePerTokenWei;
        uint160 sqrtPriceX96;
        int24 expectedTick;
        int24 tickLower;
        int24 tickUpper;
        uint256 epochDuration;
        uint256 twapWindow;
        uint256 maxSettleDelay;
        uint256 minSpend;
        uint256 spendBps;
        uint256 maxSpendPerEpoch;
        uint256 maxBuyPerEpoch;
        uint256 maxSlippageBps;
        int256 maxTwapRiseTicks;
        uint256 deadlineWindow;
    }

    uint24 public constant POOL_FEE = 2500;
    uint256 public constant LP_AMOUNT = 960_000_000e18;
    uint256 public constant FOUNDER_POOL_AMOUNT = 40_000_000e18;

    address public immutable deployer;
    bool public done;

    address public tsea;
    address public feeVault;
    address public feeRouter;
    address public burnEngine;
    address public founderPool;
    address public founderLock;
    address public pool;
    uint256 public tokenId;

    event TidesealDeployed(
        address indexed tsea,
        address indexed pool,
        address indexed feeVault,
        address feeRouter,
        address burnEngine,
        address founderPool,
        address founderLock,
        uint256 tokenId
    );

    error NotDeployer();
    error AlreadyDone();
    error BadConfig();
    error AddressMismatch();
    error PoolTickMismatch();
    error PoolPriceMismatch();
    error LiquidityZero();

    constructor() {
        deployer = msg.sender;
    }

    /// @dev CREATE address for nonces 1..127: rlp([deployer, nonce]).
    function _createAddress(address origin, uint256 nonce) internal pure returns (address) {
        require(nonce > 0 && nonce < 128, "NONCE");
        return address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xd6), bytes1(0x94), origin, bytes1(uint8(nonce))))))
        );
    }

    /// @notice One-shot deployment. Callable only by the bootstrap deployer, only once.
    function deploy(DeployConfig calldata cfg) external {
        if (msg.sender != deployer) revert NotDeployer();
        if (done) revert AlreadyDone();
        if (
            cfg.wbnb == address(0) || cfg.npm == address(0) || cfg.swapRouter == address(0)
                || cfg.burnEngineDeployer == address(0) || cfg.opsVault == address(0) || cfg.bountyVault == address(0)
                || cfg.communityVault == address(0) || cfg.founder == address(0)
        ) revert BadConfig();
        if (
            cfg.tickLower >= cfg.tickUpper || cfg.tickLower % 50 != 0 || cfg.tickUpper % 50 != 0
                || cfg.tickLower < -887272 || cfg.tickUpper > 887272
        ) {
            revert BadConfig();
        }
        if (cfg.sqrtPriceX96 == 0) revert BadConfig();

        done = true;
        uint256 launchTime = block.timestamp;

        // nonce 1: token (supply minted to this contract)
        TSEA t = new TSEA();
        tsea = address(t);

        // predictable CREATE addresses for the next five contracts of this contract
        address predictedFeeRouter = _createAddress(address(this), 2);
        address predictedFounderPool = _createAddress(address(this), 3);
        address predictedFounderLock = _createAddress(address(this), 4);
        // BurnEngineDeployer's first CREATE (nonce 1) is the BurnEngine address.
        address predictedBurnEngine = _createAddress(cfg.burnEngineDeployer, 1);
        address predictedFeeVault = _createAddress(address(this), 5);

        // nonce 2: FeeRouter
        FeeRouter fr =
            new FeeRouter(address(t), cfg.wbnb, predictedBurnEngine, cfg.opsVault, cfg.bountyVault, cfg.communityVault);
        if (address(fr) != predictedFeeRouter) revert AddressMismatch();
        feeRouter = address(fr);

        // nonce 3: FounderPool
        FounderPool fp = new FounderPool(
            address(t),
            cfg.wbnb,
            predictedFeeRouter,
            predictedFounderLock,
            cfg.founder,
            predictedBurnEngine,
            launchTime,
            cfg.strikePerTokenWei
        );
        if (address(fp) != predictedFounderPool) revert AddressMismatch();
        founderPool = address(fp);

        // nonce 4: FounderLock
        FounderLock fl = new FounderLock(address(t), cfg.founder, predictedFounderPool, launchTime);
        if (address(fl) != predictedFounderLock) revert AddressMismatch();
        founderLock = address(fl);

        // pool ordering + create/initialize at the configured tick boundary
        bool tokenIsToken0 = address(t) < cfg.wbnb;
        if (cfg.expectedTick != (tokenIsToken0 ? cfg.tickLower : cfg.tickUpper)) revert BadConfig();
        address token0 = tokenIsToken0 ? address(t) : cfg.wbnb;
        address token1 = tokenIsToken0 ? cfg.wbnb : address(t);

        address poolAddr = INonfungiblePositionManager(cfg.npm)
            .createAndInitializePoolIfNecessary(token0, token1, POOL_FEE, cfg.sqrtPriceX96);
        if (poolAddr == address(0)) revert AddressMismatch();
        pool = poolAddr;

        // NOTE: PancakeSwap v3's increaseObservationCardinalityNext writes every slot upfront, so
        // 16,000 slots cannot fit in one transaction. The observation cardinality is grown after
        // deployment in chunks (32 x 500 slots) via the TIDESEAL keeper (see docs/DEPLOYMENT.md);
        // BurnEngine stays fail-closed (`observe` reverts OLD) until the oracle has enough history.
        (uint160 curSqrtPrice, int24 curTick,,,,,) = IPancakeV3Pool(poolAddr).slot0();
        if (curTick != cfg.expectedTick) revert PoolTickMismatch();
        if (curSqrtPrice != cfg.sqrtPriceX96) revert PoolPriceMismatch();

        // BurnEngine via the one-shot helper (pool now known); must land at the predicted address
        address be = IBurnEngineDeployer(cfg.burnEngineDeployer)
            .deployBurnEngine(
                address(t),
                cfg.wbnb,
                poolAddr,
                cfg.swapRouter,
                predictedFounderPool,
                launchTime,
                cfg.epochDuration,
                cfg.twapWindow,
                cfg.maxSettleDelay,
                cfg.minSpend,
                cfg.spendBps,
                cfg.maxSpendPerEpoch,
                cfg.maxBuyPerEpoch,
                cfg.maxSlippageBps,
                cfg.maxTwapRiseTicks,
                cfg.deadlineWindow,
                cfg.tickLower,
                cfg.tickUpper
            );
        if (be != predictedBurnEngine) revert AddressMismatch();
        burnEngine = be;

        // single-sided LP position: 960,000,000 TSEA, 0 WBNB, recipient = predicted FeeVault address
        IERC20(address(t)).forceApprove(cfg.npm, LP_AMOUNT);
        uint256 amount0Desired = tokenIsToken0 ? LP_AMOUNT : 0;
        uint256 amount1Desired = tokenIsToken0 ? 0 : LP_AMOUNT;

        (uint256 tid, uint128 liquidity,,) = INonfungiblePositionManager(cfg.npm)
            .mint(
                INonfungiblePositionManager.MintParams({
                    token0: token0,
                    token1: token1,
                    fee: POOL_FEE,
                    tickLower: cfg.tickLower,
                    tickUpper: cfg.tickUpper,
                    amount0Desired: amount0Desired,
                    amount1Desired: amount1Desired,
                    amount0Min: 0,
                    amount1Min: 0,
                    recipient: predictedFeeVault,
                    deadline: block.timestamp
                })
            );
        if (liquidity == 0) revert LiquidityZero();
        if (INonfungiblePositionManager(cfg.npm).ownerOf(tid) != predictedFeeVault) revert AddressMismatch();
        IERC20(address(t)).forceApprove(cfg.npm, 0);

        // nonce 5: FeeVault with immutable tokenId
        FeeVault fv = new FeeVault(cfg.npm, predictedFeeRouter, address(t), cfg.wbnb, tid);
        if (address(fv) != predictedFeeVault) revert AddressMismatch();
        feeVault = address(fv);
        tokenId = tid;

        // seed FounderPool (40,000,000 TSEA) and burn any dust left in Bootstrap
        IERC20(address(t)).safeTransfer(predictedFounderPool, FOUNDER_POOL_AMOUNT);
        uint256 dust = IERC20(address(t)).balanceOf(address(this));
        if (dust > 0) IBurnable(address(t)).burn(dust);

        emit TidesealDeployed(
            address(t), poolAddr, address(fv), predictedFeeRouter, be, predictedFounderPool, predictedFounderLock, tid
        );
    }
}
