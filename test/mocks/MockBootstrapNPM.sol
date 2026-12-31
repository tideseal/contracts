// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {INonfungiblePositionManager} from "../../src/interfaces/IPancakeV3.sol";
import {TickMath} from "../../src/libraries/TickMath.sol";

/// @dev Minimal PancakeSwap v3 pool surface used by Bootstrap (slot0) and BurnEngine constructor (code).
///      The tick is derived from sqrtPriceX96 exactly as a real pool would initialize it.
contract MockBootstrapPool {
    uint160 public sqrtPriceX96;
    int24 public tick;
    bool public initialized;
    address public token0;
    address public token1;
    uint24 public fee;
    uint128 public activeLiquidity;

    function _setActiveLiquidity(uint128 activeLiquidity_) external {
        activeLiquidity = activeLiquidity_;
    }

    function _initialize(uint160 sqrtPriceX96_, int24 tick_) external {
        require(!initialized, "ALREADY_INIT");
        sqrtPriceX96 = sqrtPriceX96_;
        tick = tick_;
        initialized = true;
    }

    function _setPair(address token0_, address token1_, uint24 fee_) external {
        token0 = token0_;
        token1 = token1_;
        fee = fee_;
    }

    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint32, bool) {
        return (sqrtPriceX96, tick, 0, 1, 1, 0, true);
    }

    function liquidity() external view returns (uint128) {
        return activeLiquidity;
    }
}

/// @dev Test-only NPM + pool for Bootstrap unit/invariant tests. It mirrors the parts of PancakeSwap v3
///      Bootstrap touches: pool create/initialize (with the real TickMath sqrt-price -> tick relation),
///      single-sided mint (including optional wei dust left in the caller), ownership, and positions.
contract MockBootstrapNPM {
    struct Pos {
        address owner;
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
    }

    MockBootstrapPool public immutable pool;

    bool public initialized;
    address public token0;
    address public token1;
    uint24 public fee;
    uint160 public sqrtPriceX96;

    uint256 public nextTokenId = 1;
    uint256 public createCalls;
    uint256 public mintCalls;
    uint256 public collectCalls;

    /// @notice Wei of the single-sided token left unused by mint (simulates real pool rounding dust).
    uint256 public dustWei;
    bool public zeroLiquidity;
    bool public revertMint;
    bool public mispricedPool;

    mapping(uint256 => Pos) internal _pos;

    constructor() {
        pool = new MockBootstrapPool();
    }

    function setDust(uint256 dustWei_) external {
        dustWei = dustWei_;
    }

    function setZeroLiquidity(bool b) external {
        zeroLiquidity = b;
    }

    function setRevertMint(bool b) external {
        revertMint = b;
    }

    function setMispricedPool(bool b) external {
        mispricedPool = b;
    }

    function createAndInitializePoolIfNecessary(address token0_, address token1_, uint24 fee_, uint160 sqrtPriceX96_)
        external
        payable
        returns (address)
    {
        require(token0_ != address(0) && token1_ != address(0) && token0_ < token1_, "SORT");
        require(fee_ == 2500, "POOL_FEE");
        require(sqrtPriceX96_ != 0, "PRICE");

        initialized = true;
        createCalls += 1;
        token0 = token0_;
        token1 = token1_;
        fee = fee_;
        int24 tick = _tickAtSqrtRatio(sqrtPriceX96_);
        // Simulates an already-initialized pool at the same tick but a different sqrt price.
        uint160 storedSqrtPriceX96 = mispricedPool ? sqrtPriceX96_ - 1 : sqrtPriceX96_;
        sqrtPriceX96 = storedSqrtPriceX96;
        pool._initialize(storedSqrtPriceX96, tick);
        pool._setPair(token0_, token1_, fee_);
        return address(pool);
    }

    /// @dev Mirrors PancakeV3Factory.getPool for the single pool this mock creates.
    function getPool(address tokenA, address tokenB, uint24 fee_) external view returns (address) {
        if (!initialized || fee_ != fee) return address(0);
        if ((tokenA == token0 && tokenB == token1) || (tokenA == token1 && tokenB == token0)) return address(pool);
        return address(0);
    }

    function mint(INonfungiblePositionManager.MintParams calldata p)
        external
        payable
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1)
    {
        require(!revertMint, "MINT_REVERT");
        require(initialized, "POOL_NOT_INIT");
        require(p.token0 == token0 && p.token1 == token1 && p.fee == fee, "PAIR");
        require(p.tickLower < p.tickUpper && p.tickLower % 50 == 0 && p.tickUpper % 50 == 0, "TICKS");
        require(p.recipient != address(0), "RECIPIENT");
        require((p.amount0Desired == 0) != (p.amount1Desired == 0), "SINGLE_SIDED");

        address tok = p.amount0Desired > 0 ? p.token0 : p.token1;
        uint256 desired = p.amount0Desired > 0 ? p.amount0Desired : p.amount1Desired;
        uint256 used = desired > dustWei ? desired - dustWei : 0;
        require(used > 0, "ZERO_LP");
        require(IERC20(tok).transferFrom(msg.sender, address(pool), used), "LP_TRANSFER");

        tokenId = nextTokenId++;
        liquidity = zeroLiquidity ? 0 : 1;
        amount0 = p.amount0Desired > 0 ? used : 0;
        amount1 = p.amount1Desired > 0 ? used : 0;
        mintCalls += 1;
        _pos[tokenId] = Pos({
            owner: p.recipient,
            token0: p.token0,
            token1: p.token1,
            fee: p.fee,
            tickLower: p.tickLower,
            tickUpper: p.tickUpper,
            liquidity: liquidity
        });
        // Model Uniswap/Pancake v3 active liquidity: [tickLower, tickUpper) is active; at tickUpper
        // (TSEA=token1 launch) active pool liquidity is zero even though the position is non-empty.
        int24 currentTick = pool.tick();
        bool active = currentTick >= p.tickLower && currentTick < p.tickUpper;
        pool._setActiveLiquidity(active ? liquidity : 0);
    }

    function ownerOf(uint256 tokenId) external view returns (address) {
        return _pos[tokenId].owner;
    }

    function positions(uint256 tokenId)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        Pos memory p = _pos[tokenId];
        return (0, address(0), p.token0, p.token1, p.fee, p.tickLower, p.tickUpper, p.liquidity, 0, 0, 0, 0);
    }

    function position(uint256 tokenId) external view returns (Pos memory) {
        return _pos[tokenId];
    }

    function collect(INonfungiblePositionManager.CollectParams calldata params)
        external
        payable
        returns (uint256 amount0, uint256 amount1)
    {
        require(msg.sender == _pos[params.tokenId].owner, "NOT_OWNER");
        collectCalls += 1;
        return (0, 0);
    }

    /// @dev Greatest tick whose sqrt ratio is <= sqrtPriceX96 (mirrors TickMath.getTickAtSqrtRatio).
    function _tickAtSqrtRatio(uint160 sqrtPriceX96_) internal pure returns (int24) {
        int24 lo = -887272;
        int24 hi = 887271;
        while (lo < hi) {
            int24 mid = int24((int256(lo) + int256(hi) + 1) / 2);
            if (TickMath.getSqrtRatioAtTick(mid) <= sqrtPriceX96_) {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        return lo;
    }
}
