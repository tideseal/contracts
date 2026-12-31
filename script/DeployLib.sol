// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {Bootstrap} from "../src/Bootstrap.sol";
import {TSEA} from "../src/TSEA.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {FeeVault} from "../src/FeeVault.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {FounderLock} from "../src/FounderLock.sol";
import {BurnEngine} from "../src/BurnEngine.sol";
import {BurnEngineDeployer} from "../src/BurnEngineDeployer.sol";
import {TickMath} from "../src/libraries/TickMath.sol";
import {INonfungiblePositionManager, IPancakeV3Factory, IPancakeV3Pool} from "../src/interfaces/IPancakeV3.sol";

/// @dev Pool getters used only for post-deployment verification (the pool pair is not part of
///      IPancakeV3Pool because Bootstrap/BurnEngine never read it).
interface IPancakeV3PoolInfo {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function slot0()
        external
        view
        returns (
            uint160 sqrtPriceX96,
            int24 tick,
            uint16 observationIndex,
            uint16 observationCardinality,
            uint16 observationCardinalityNext,
            uint32 feeProtocol,
            bool unlocked
        );
    function liquidity() external view returns (uint128);
}

/// @title DeployLib
/// @notice Pure configuration, prediction, validation and post-deployment verification helpers for the
///         one-shot TIDESEAL Bootstrap deployment (deep-audit finding L-03).
/// @dev Single source of truth for the deployment parameters. There are no hand-encoded transaction
///      fields: `script/Deploy.s.sol` builds `Bootstrap.DeployConfig` exclusively from this library.
///
///      Range parameters: the active upper range is the founder-approved ~$10B FDV target (1 Jan 2027;
///      token0 tickUpper = -38250, token1 tickLower = 38250, effective upper FDV $9,994,754,659.87 at
///      BNB $458). If the upper range changes again:
///        1. Edit `TOKEN0_TICK_UPPER` below (the single edit point; `TOKEN0_TICK_LOWER` stays -160350).
///        2. The token1 orientation range is derived by negation (`[-upper, -lower]`) and the launch
///           tick is always the single-sided boundary (`tickLower` for TSEA = token0, `tickUpper` for
///           TSEA = token1).
///        3. `sqrtPriceX96` is derived from `TickMath.getSqrtRatioAtTick(expectedTick)` and the strike
///           is derived from `expectedTick`; `validateConfig` rejects any inconsistency.
///        4. Update the pinned expectations in `test/DeployScript.t.sol`, `test/DeploymentParams.t.sol`
///           and `docs/DEPLOYMENT.md`.
library DeployLib {
    // --------------------------------------------------------------------------------------------
    // Canonical BNB Smart Chain mainnet addresses (chain ID 56)
    // Official PancakeSwap v3 deployment (developer.pancakeswap.finance/contracts/v3/addresses).
    // --------------------------------------------------------------------------------------------
    address internal constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address internal constant PANCAKE_V3_FACTORY = 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865;
    address internal constant NPM = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
    /// @notice PancakeSwap v3 SwapRouter (8-field exactInputSingle/exactOutputSingle structs with deadline).
    address internal constant SWAP_ROUTER = 0x1b81D678ffb9C0263b24A97847620C99d213eB14;
    /// @notice SmartRouter: incompatible 7-field structs without `deadline`; must never be used.
    address internal constant SMART_ROUTER = 0x13f4EA83D0bd40E75C8222255bc855a974568Dd4;

    uint24 internal constant POOL_FEE = 2500;
    int24 internal constant TICK_SPACING = 50;

    // --------------------------------------------------------------------------------------------
    // Spec v1.5 launch/range parameters (BNB/USD $458 snapshot; launch FDV target $50,000;
    // active upper FDV target $10,000,000,000, founder-approved 1 Jan 2027)
    // --------------------------------------------------------------------------------------------
    /// @notice TSEA = token0 (TSEA < WBNB): WBNB-per-TSEA ticks, single-sided TSEA starts at tickLower.
    int24 internal constant TOKEN0_TICK_LOWER = -160350;
    /// @notice Upper range boundary for TSEA = token0. SINGLE EDIT POINT if the upper range changes again:
    ///         token1 ticks are derived as `[-TOKEN0_TICK_UPPER, -TOKEN0_TICK_LOWER]`.
    ///         Active value `-38250` is the founder-approved ~$10B upper target (effective upper FDV
    ///         $9,994,754,659.87; upper strike 21,822,608,427,667,810 wei/TSEA; max WBNB at range top
    ///         ~46,767.34 WBNB). The earlier $250M example used `-75150` (effective $249,635,084.13).
    int24 internal constant TOKEN0_TICK_UPPER = -38250;
    /// @notice Effective strike at the launch tick `-160350` (token0) / `+160350` (token1):
    ///         WBNB wei per whole TSEA (18 decimals). Effective launch FDV $49,808.29 at BNB $458.
    ///         `validateConfig` asserts this equals the TickMath-derived quote for both orientations.
    uint256 internal constant STRIKE_PER_TOKEN_WEI = 108_751_725_172;
    /// @notice BNB/USD snapshot used to derive the ticks and the strike above.
    uint256 internal constant BNB_USD_SNAPSHOT = 458;
    /// @notice Launch FDV target in USD (effective value is lower: $49,808.29, tick-rounded down).
    uint256 internal constant LAUNCH_TARGET_FDV_USD = 50_000;

    // --------------------------------------------------------------------------------------------
    // Tide Engine (BurnEngine) parameters
    // --------------------------------------------------------------------------------------------
    uint256 internal constant EPOCH_DURATION = 7 days;
    uint256 internal constant TWAP_WINDOW = 3600;
    uint256 internal constant MAX_SETTLE_DELAY = 1800;
    uint256 internal constant MIN_SPEND = 0.05 ether;
    uint256 internal constant SPEND_BPS = 2500;
    uint256 internal constant MAX_SPEND_PER_EPOCH = 2 ether;
    uint256 internal constant MAX_BUY_PER_EPOCH = 5_000_000e18;
    uint256 internal constant MAX_SLIPPAGE_BPS = 150;
    int256 internal constant MAX_TWAP_RISE_TICKS = 487;
    uint256 internal constant DEADLINE_WINDOW = 300;

    // --------------------------------------------------------------------------------------------
    // Supply / allocation (S5-flex 4% founder pool)
    // --------------------------------------------------------------------------------------------
    uint256 internal constant TOTAL_SUPPLY = 1_000_000_000e18;
    uint256 internal constant LP_AMOUNT = 960_000_000e18;
    uint256 internal constant FOUNDER_POOL_AMOUNT = 40_000_000e18;
    uint256 internal constant REDEEM_AMOUNT = 5_000_000e18;
    uint256 internal constant COMMITMENT_AMOUNT = 35_000_000e18;
    /// @notice Maximum single-sided mint dust burned by Bootstrap (fork run observed 921 wei).
    uint256 internal constant MAX_DUST_WEI = 1e6;

    // --------------------------------------------------------------------------------------------
    // Errors
    // --------------------------------------------------------------------------------------------
    error ZeroAddress();
    error SmartRouterNotAllowed();
    error VaultsNotDistinct();
    error FounderIsVault();
    error BadTicks();
    error ExpectedTickNotBoundary();
    error SqrtPriceMismatch();
    error StrikeMismatch();
    error BadEngineParams();
    error WrongWbnb();
    error WrongNpm();
    error WrongSwapRouter();
    error WrongRange();
    error WrongStrike();
    error KnownStrikeMismatch();
    error WrongEngineParams();
    error PoolAlreadyExists(address tsea, address pool);
    error VerifyFailed(string field);

    /// @notice Addresses produced by the deterministic CREATE sequence of the deploy script.
    /// @dev `bootstrap` and `burnEngineDeployer` are the deployer's txs at `nonce` and `nonce + 1`;
    ///      the remaining contracts are CREATE children of those two deployments.
    struct Predicted {
        address bootstrap;
        address burnEngineDeployer;
        address tsea;
        address feeRouter;
        address founderPool;
        address founderLock;
        address feeVault;
        address burnEngine;
    }

    // --------------------------------------------------------------------------------------------
    // CREATE address prediction
    // --------------------------------------------------------------------------------------------

    /// @notice CREATE address of `origin` at `nonce`, RLP-encoded as `[origin, nonce]`.
    /// @dev Matches `Bootstrap._createAddress` for nonces 1..127 and `vm.computeCreateAddress` for
    ///      every uint256 nonce (including nonce 0 and nonces >= 128).
    function computeCreateAddress(address origin, uint256 nonce) internal pure returns (address) {
        bytes memory nonceEnc;
        if (nonce == 0) {
            nonceEnc = hex"80";
        } else if (nonce < 128) {
            nonceEnc = abi.encodePacked(uint8(nonce));
        } else {
            uint256 len;
            uint256 n = nonce;
            while (n != 0) {
                len++;
                n >>= 8;
            }
            nonceEnc = new bytes(len + 1);
            nonceEnc[0] = bytes1(uint8(0x80 + len));
            uint256 v = nonce;
            for (uint256 i = len; i > 0; --i) {
                nonceEnc[i] = bytes1(uint8(v & 0xff));
                v >>= 8;
            }
        }
        // payload = 0x94 || origin (21 bytes) || nonceEnc (1..33 bytes) = 22..54 bytes (<= 55).
        uint256 payloadLen = 21 + nonceEnc.length;
        bytes memory rlp = abi.encodePacked(bytes1(uint8(0xc0 + payloadLen)), bytes1(0x94), origin, nonceEnc);
        return address(uint160(uint256(keccak256(rlp))));
    }

    /// @notice Predicts every address of the deployment for a deployer at `nonce`.
    function predict(address deployer, uint256 nonce) internal pure returns (Predicted memory p) {
        p.bootstrap = computeCreateAddress(deployer, nonce);
        p.burnEngineDeployer = computeCreateAddress(deployer, nonce + 1);
        _predictChildren(p);
    }

    /// @notice Rebuilds the predicted child addresses from an already-known Bootstrap and helper.
    function predictFromBootstrap(address bootstrap, address burnEngineDeployer)
        internal
        pure
        returns (Predicted memory p)
    {
        p.bootstrap = bootstrap;
        p.burnEngineDeployer = burnEngineDeployer;
        _predictChildren(p);
    }

    function _predictChildren(Predicted memory p) private pure {
        // Bootstrap CREATE nonces 1..5: TSEA, FeeRouter, FounderPool, FounderLock, FeeVault.
        p.tsea = computeCreateAddress(p.bootstrap, 1);
        p.feeRouter = computeCreateAddress(p.bootstrap, 2);
        p.founderPool = computeCreateAddress(p.bootstrap, 3);
        p.founderLock = computeCreateAddress(p.bootstrap, 4);
        p.feeVault = computeCreateAddress(p.bootstrap, 5);
        // BurnEngine is the first CREATE (nonce 1) of BurnEngineDeployer.
        p.burnEngine = computeCreateAddress(p.burnEngineDeployer, 1);
    }

    // --------------------------------------------------------------------------------------------
    // Range / price / strike helpers
    // --------------------------------------------------------------------------------------------

    /// @notice Token ordering in the PancakeSwap v3 pool (Bootstrap uses `tsea < wbnb`).
    function tokenIsToken0(address tsea, address wbnb) internal pure returns (bool) {
        return tsea < wbnb;
    }

    /// @notice Returns the full range and launch tick for the TSEA/WBNB pool orientation.
    /// @dev TSEA = token0: `[TOKEN0_TICK_LOWER, TOKEN0_TICK_UPPER]`, single-sided TSEA at `tickLower`.
    ///      TSEA = token1: `[-TOKEN0_TICK_UPPER, -TOKEN0_TICK_LOWER]`, single-sided TSEA at `tickUpper`.
    function rangeFor(bool tokenIsToken0_)
        internal
        pure
        returns (int24 tickLower, int24 tickUpper, int24 expectedTick)
    {
        if (tokenIsToken0_) {
            tickLower = TOKEN0_TICK_LOWER;
            tickUpper = TOKEN0_TICK_UPPER;
            expectedTick = tickLower;
        } else {
            tickLower = -TOKEN0_TICK_UPPER;
            tickUpper = -TOKEN0_TICK_LOWER;
            expectedTick = tickUpper;
        }
    }

    /// @notice Exact pool sqrtPriceX96 at launch (`TickMath.getSqrtRatioAtTick(expectedTick)`).
    function sqrtPriceX96For(int24 tick) internal pure returns (uint160) {
        return TickMath.getSqrtRatioAtTick(tick);
    }

    /// @notice WBNB wei per whole TSEA (18 decimals) implied by `tick`, normalized for both orientations.
    /// @dev Mirrors the quote math in `BurnEngine._quoteAtTick`: token0 = TSEA gives WBNB/TSEA directly;
    ///      token1 = TSEA inverts the pool price. Uses the same single-step formula as
    ///      `test/DeploymentParams.t.sol` when `sqrtRatioX96 <= uint128.max` and a 512-bit fallback
    ///      for larger ratios.
    function strikeAtTick(bool tokenIsToken0_, int24 tick) internal pure returns (uint256) {
        uint160 sqrtRatioX96 = TickMath.getSqrtRatioAtTick(tick);
        uint256 s = uint256(sqrtRatioX96);
        if (tokenIsToken0_) {
            // token0 = TSEA, token1 = WBNB: pool price (token1/token0) is WBNB wei per TSEA wei.
            if (s <= type(uint128).max) {
                return Math.mulDiv(s * s, 1e18, uint256(1) << 192);
            }
            uint256 ratioX128Out = Math.mulDiv(s, s, uint256(1) << 64);
            return Math.mulDiv(ratioX128Out, 1e18, uint256(1) << 128);
        }
        // token0 = WBNB, token1 = TSEA: pool price is TSEA wei per WBNB wei; invert it.
        if (s <= type(uint128).max) {
            return Math.mulDiv(1e18, uint256(1) << 192, s * s);
        }
        uint256 ratioX128In = Math.mulDiv(s, s, uint256(1) << 64);
        return Math.mulDiv(1e18, uint256(1) << 128, ratioX128In);
    }

    /// @notice Strike implied by the launch tick of the given orientation.
    function expectedStrike(bool tokenIsToken0_) internal pure returns (uint256) {
        (,, int24 expectedTick) = rangeFor(tokenIsToken0_);
        return strikeAtTick(tokenIsToken0_, expectedTick);
    }

    // --------------------------------------------------------------------------------------------
    // Config construction
    // --------------------------------------------------------------------------------------------

    /// @notice Builds the mainnet `Bootstrap.DeployConfig` with canonical PancakeSwap v3 addresses and
    ///         the frozen spec v1.5 / S5-flex parameters. Only deployment-specific addresses are inputs.
    function buildMainnetConfig(
        bool tokenIsToken0_,
        address burnEngineDeployer,
        address opsVault,
        address bountyVault,
        address communityVault,
        address founder
    ) internal pure returns (Bootstrap.DeployConfig memory) {
        return buildConfigWith(
            WBNB, NPM, SWAP_ROUTER, tokenIsToken0_, burnEngineDeployer, opsVault, bountyVault, communityVault, founder
        );
    }

    /// @notice Generic config builder with injectable external addresses (used by the mainnet builder
    ///         and by local mock dry-run tests). Range, sqrt price, strike and engine parameters always
    ///         come from this library's constants.
    function buildConfigWith(
        address wbnb,
        address npm,
        address swapRouter,
        bool tokenIsToken0_,
        address burnEngineDeployer,
        address opsVault,
        address bountyVault,
        address communityVault,
        address founder
    ) internal pure returns (Bootstrap.DeployConfig memory cfg) {
        (int24 tickLower, int24 tickUpper, int24 expectedTick) = rangeFor(tokenIsToken0_);
        cfg = Bootstrap.DeployConfig({
            wbnb: wbnb,
            npm: npm,
            swapRouter: swapRouter,
            burnEngineDeployer: burnEngineDeployer,
            opsVault: opsVault,
            bountyVault: bountyVault,
            communityVault: communityVault,
            founder: founder,
            strikePerTokenWei: STRIKE_PER_TOKEN_WEI,
            sqrtPriceX96: sqrtPriceX96For(expectedTick),
            expectedTick: expectedTick,
            tickLower: tickLower,
            tickUpper: tickUpper,
            epochDuration: EPOCH_DURATION,
            twapWindow: TWAP_WINDOW,
            maxSettleDelay: MAX_SETTLE_DELAY,
            minSpend: MIN_SPEND,
            spendBps: SPEND_BPS,
            maxSpendPerEpoch: MAX_SPEND_PER_EPOCH,
            maxBuyPerEpoch: MAX_BUY_PER_EPOCH,
            maxSlippageBps: MAX_SLIPPAGE_BPS,
            maxTwapRiseTicks: MAX_TWAP_RISE_TICKS,
            deadlineWindow: DEADLINE_WINDOW
        });
    }

    // --------------------------------------------------------------------------------------------
    // Pre-broadcast validation
    // --------------------------------------------------------------------------------------------

    /// @notice Pre-broadcast guard: reverts if `factory.getPool(tsea, wbnb, fee)` is already non-zero.
    /// @dev Called by `Deploy.run` before `vm.startBroadcast()` with the predicted TSEA address and the
    ///      canonical Factory. A non-zero pool means the predicted TSEA address is already in use (or a
    ///      previous attempt created a pool), so the script aborts before sending any transaction.
    ///      Even without this guard, `Bootstrap.deploy` is atomic: if a pool for (TSEA, WBNB, 2500)
    ///      already exists at another price/tick, `createAndInitializePoolIfNecessary` returns it
    ///      unchanged and Bootstrap reverts `PoolTickMismatch` / `PoolPriceMismatch`, rolling back the
    ///      whole deployment transaction.
    function requirePoolAbsent(address factory, address tsea, address wbnb, uint24 fee) internal view {
        address pool = IPancakeV3Factory(factory).getPool(tsea, wbnb, fee);
        if (pool != address(0)) revert PoolAlreadyExists(tsea, pool);
    }

    /// @notice Full mainnet policy check: shape, canonical external addresses, exact current range,
    ///         TickMath-consistent sqrtPriceX96/strike, known strike constant, and frozen engine params.
    /// @dev Reverts before any transaction is broadcast. A pre-existing pool at the predicted TSEA
    ///      address is checked separately by the script via `Factory.getPool(predictedTSEA, WBNB, 2500)`.
    function validateConfig(Bootstrap.DeployConfig memory cfg, bool tokenIsToken0_) internal pure {
        validateShape(cfg, tokenIsToken0_);

        if (cfg.wbnb != WBNB) revert WrongWbnb();
        if (cfg.npm != NPM) revert WrongNpm();
        if (cfg.swapRouter != SWAP_ROUTER) revert WrongSwapRouter();

        (int24 tickLower, int24 tickUpper, int24 expectedTick) = rangeFor(tokenIsToken0_);
        if (cfg.tickLower != tickLower || cfg.tickUpper != tickUpper || cfg.expectedTick != expectedTick) {
            revert WrongRange();
        }
        if (cfg.strikePerTokenWei != STRIKE_PER_TOKEN_WEI) revert WrongStrike();
        // The known strike must equal the TickMath-derived quote in both orientations. If a range edit
        // ever moves the launch tick, this fails loudly instead of deploying a stale strike.
        if (expectedStrike(true) != STRIKE_PER_TOKEN_WEI || expectedStrike(false) != STRIKE_PER_TOKEN_WEI) {
            revert KnownStrikeMismatch();
        }
        if (
            cfg.epochDuration != EPOCH_DURATION || cfg.twapWindow != TWAP_WINDOW
                || cfg.maxSettleDelay != MAX_SETTLE_DELAY || cfg.minSpend != MIN_SPEND || cfg.spendBps != SPEND_BPS
                || cfg.maxSpendPerEpoch != MAX_SPEND_PER_EPOCH || cfg.maxBuyPerEpoch != MAX_BUY_PER_EPOCH
                || cfg.maxSlippageBps != MAX_SLIPPAGE_BPS || cfg.maxTwapRiseTicks != MAX_TWAP_RISE_TICKS
                || cfg.deadlineWindow != DEADLINE_WINDOW
        ) revert WrongEngineParams();
    }

    /// @notice Orientation-agnostic shape check for a `Bootstrap.DeployConfig`: nonzero and distinct
    ///         participant addresses, SmartRouter rejection, tick spacing/bounds, single-sided boundary
    ///         expectedTick, exact TickMath sqrtPriceX96, derived strike, and valid engine parameters.
    /// @dev Used by `validateConfig` and by local mock dry-run tests (which inject mock externals).
    function validateShape(Bootstrap.DeployConfig memory cfg, bool tokenIsToken0_) internal pure {
        if (
            cfg.wbnb == address(0) || cfg.npm == address(0) || cfg.swapRouter == address(0)
                || cfg.burnEngineDeployer == address(0) || cfg.opsVault == address(0) || cfg.bountyVault == address(0)
                || cfg.communityVault == address(0) || cfg.founder == address(0)
        ) revert ZeroAddress();

        if (cfg.swapRouter == SMART_ROUTER) revert SmartRouterNotAllowed();
        if (
            cfg.opsVault == cfg.bountyVault || cfg.opsVault == cfg.communityVault
                || cfg.bountyVault == cfg.communityVault
        ) {
            revert VaultsNotDistinct();
        }
        if (cfg.founder == cfg.opsVault || cfg.founder == cfg.bountyVault || cfg.founder == cfg.communityVault) {
            revert FounderIsVault();
        }

        if (
            cfg.tickLower >= cfg.tickUpper || cfg.tickLower % TICK_SPACING != 0 || cfg.tickUpper % TICK_SPACING != 0
                || cfg.tickLower < TickMath.MIN_TICK || cfg.tickUpper > TickMath.MAX_TICK
        ) revert BadTicks();

        // Single-sided LP: TSEA = token0 starts at tickLower; TSEA = token1 starts at tickUpper.
        int24 boundary = tokenIsToken0_ ? cfg.tickLower : cfg.tickUpper;
        if (cfg.expectedTick != boundary) revert ExpectedTickNotBoundary();

        uint160 exactSqrtPrice = TickMath.getSqrtRatioAtTick(cfg.expectedTick);
        if (cfg.sqrtPriceX96 == 0 || cfg.sqrtPriceX96 != exactSqrtPrice) revert SqrtPriceMismatch();

        uint256 derivedStrike = strikeAtTick(tokenIsToken0_, cfg.expectedTick);
        if (derivedStrike == 0 || cfg.strikePerTokenWei != derivedStrike) revert StrikeMismatch();

        if (
            cfg.epochDuration == 0 || cfg.twapWindow == 0 || cfg.maxSettleDelay == 0
                || cfg.maxSettleDelay >= cfg.epochDuration || cfg.minSpend == 0 || cfg.maxSpendPerEpoch < cfg.minSpend
                || cfg.spendBps == 0 || cfg.spendBps > 10_000 || cfg.maxBuyPerEpoch == 0 || cfg.maxSlippageBps == 0
                || cfg.maxSlippageBps >= 10_000 || cfg.maxTwapRiseTicks <= 0 || cfg.deadlineWindow == 0
                || cfg.twapWindow > type(uint32).max || cfg.maxSettleDelay > type(uint32).max - cfg.twapWindow
        ) revert BadEngineParams();
    }

    // --------------------------------------------------------------------------------------------
    // Post-deployment verification
    // --------------------------------------------------------------------------------------------

    /// @notice Verifies the complete post-deployment state of a Bootstrap deployment against `cfg`.
    /// @dev Reverts `VerifyFailed(field)` on the first mismatch. Callable read-only against a live
    ///      deployment (see `Deploy.verify`). The script additionally checks factory linkage on mainnet.
    function verifyDeployment(Bootstrap bootstrap, Bootstrap.DeployConfig memory cfg, address expectedDeployer)
        internal
        view
    {
        if (!bootstrap.done()) revert VerifyFailed("bootstrap.done");
        if (bootstrap.deployer() != expectedDeployer) revert VerifyFailed("bootstrap.deployer");
        if (bootstrap.LP_AMOUNT() != LP_AMOUNT) revert VerifyFailed("bootstrap.LP_AMOUNT");
        if (bootstrap.FOUNDER_POOL_AMOUNT() != FOUNDER_POOL_AMOUNT) {
            revert VerifyFailed("bootstrap.FOUNDER_POOL_AMOUNT");
        }
        if (bootstrap.POOL_FEE() != POOL_FEE) revert VerifyFailed("bootstrap.POOL_FEE");

        Predicted memory p = predictFromBootstrap(address(bootstrap), cfg.burnEngineDeployer);
        address tseaAddr = bootstrap.tsea();
        address feeRouterAddr = bootstrap.feeRouter();
        address founderPoolAddr = bootstrap.founderPool();
        address founderLockAddr = bootstrap.founderLock();
        address feeVaultAddr = bootstrap.feeVault();
        address burnEngineAddr = bootstrap.burnEngine();
        address poolAddr = bootstrap.pool();

        if (tseaAddr != p.tsea || tseaAddr.code.length == 0) revert VerifyFailed("tsea address");
        if (feeRouterAddr != p.feeRouter || feeRouterAddr.code.length == 0) revert VerifyFailed("feeRouter address");
        if (founderPoolAddr != p.founderPool || founderPoolAddr.code.length == 0) {
            revert VerifyFailed("founderPool address");
        }
        if (founderLockAddr != p.founderLock || founderLockAddr.code.length == 0) {
            revert VerifyFailed("founderLock address");
        }
        if (feeVaultAddr != p.feeVault || feeVaultAddr.code.length == 0) revert VerifyFailed("feeVault address");
        if (burnEngineAddr != p.burnEngine || burnEngineAddr.code.length == 0) {
            revert VerifyFailed("burnEngine address");
        }
        if (poolAddr == address(0) || poolAddr.code.length == 0) revert VerifyFailed("pool address");
        if (cfg.burnEngineDeployer.code.length == 0) revert VerifyFailed("burnEngineDeployer code");

        BurnEngineDeployer engineDeployer = BurnEngineDeployer(cfg.burnEngineDeployer);
        if (engineDeployer.controller() != address(bootstrap)) revert VerifyFailed("engineDeployer.controller");
        if (!engineDeployer.used()) revert VerifyFailed("engineDeployer.used");

        address token0 = p.tsea < cfg.wbnb ? p.tsea : cfg.wbnb;
        address token1 = p.tsea < cfg.wbnb ? cfg.wbnb : p.tsea;

        // --- Token supply and balances -----------------------------------------------------------
        {
            TSEA token = TSEA(tseaAddr);
            uint256 supply = token.totalSupply();
            if (supply > TOTAL_SUPPLY || TOTAL_SUPPLY - supply > MAX_DUST_WEI) revert VerifyFailed("tsea supply");
            if (token.balanceOf(address(bootstrap)) != 0) revert VerifyFailed("bootstrap tsea balance");
            if (token.balanceOf(founderPoolAddr) != FOUNDER_POOL_AMOUNT) {
                revert VerifyFailed("founderPool tsea balance");
            }
            if (token.balanceOf(feeVaultAddr) != 0) revert VerifyFailed("feeVault tsea balance");
            if (token.balanceOf(founderLockAddr) != 0) revert VerifyFailed("founderLock tsea balance");
            uint256 poolTsea = token.balanceOf(poolAddr);
            if (poolTsea > LP_AMOUNT || LP_AMOUNT - poolTsea > MAX_DUST_WEI) revert VerifyFailed("pool tsea balance");
        }

        // --- Pool state --------------------------------------------------------------------------
        {
            IPancakeV3PoolInfo pool = IPancakeV3PoolInfo(poolAddr);
            if (pool.token0() != token0 || pool.token1() != token1) revert VerifyFailed("pool pair");
            if (pool.fee() != POOL_FEE) revert VerifyFailed("pool fee");
            (uint160 sqrtPriceX96, int24 tick,,,,,) = IPancakeV3Pool(poolAddr).slot0();
            if (tick != cfg.expectedTick) revert VerifyFailed("pool tick");
            if (sqrtPriceX96 != cfg.sqrtPriceX96) revert VerifyFailed("pool sqrtPriceX96");
            // Do not require active pool liquidity here: at launch TSEA=token0 sits at tickLower
            // (active > 0) while TSEA=token1 sits at tickUpper (active pool liquidity == 0 by
            // Uniswap/Pancake v3 range semantics). The minted LP position liquidity is checked below.
        }

        // --- LP NFT / FeeVault -------------------------------------------------------------------
        {
            uint256 tid = bootstrap.tokenId();
            if (tid == 0) revert VerifyFailed("tokenId");
            INonfungiblePositionManager npm = INonfungiblePositionManager(cfg.npm);
            if (npm.ownerOf(tid) != feeVaultAddr) revert VerifyFailed("lp owner");
            (
                ,,
                address posToken0,
                address posToken1,
                uint24 posFee,
                int24 posTickLower,
                int24 posTickUpper,
                uint128 posLiquidity,,,,
            ) = npm.positions(tid);
            if (posToken0 != token0 || posToken1 != token1) revert VerifyFailed("lp pair");
            if (posFee != POOL_FEE) revert VerifyFailed("lp fee");
            if (posTickLower != cfg.tickLower || posTickUpper != cfg.tickUpper) revert VerifyFailed("lp range");
            if (posLiquidity == 0) revert VerifyFailed("lp liquidity");

            FeeVault fv = FeeVault(feeVaultAddr);
            if (address(fv.NPM()) != cfg.npm) revert VerifyFailed("feeVault.NPM");
            if (address(fv.feeRouter()) != feeRouterAddr) revert VerifyFailed("feeVault.feeRouter");
            if (fv.token0() != token0 || fv.token1() != token1) revert VerifyFailed("feeVault pair");
            if (fv.POOL_FEE() != POOL_FEE) revert VerifyFailed("feeVault.POOL_FEE");
            if (fv.tokenId() != tid) revert VerifyFailed("feeVault.tokenId");
        }

        // --- FeeRouter ---------------------------------------------------------------------------
        {
            FeeRouter fr = FeeRouter(feeRouterAddr);
            if (address(fr.TSEA()) != tseaAddr) revert VerifyFailed("feeRouter.TSEA");
            if (address(fr.WBNB()) != cfg.wbnb) revert VerifyFailed("feeRouter.WBNB");
            if (fr.burnEngine() != burnEngineAddr) revert VerifyFailed("feeRouter.burnEngine");
            if (fr.opsVault() != cfg.opsVault) revert VerifyFailed("feeRouter.opsVault");
            if (fr.bountyVault() != cfg.bountyVault) revert VerifyFailed("feeRouter.bountyVault");
            if (fr.communityVault() != cfg.communityVault) revert VerifyFailed("feeRouter.communityVault");
        }

        // --- FounderPool / FounderLock -----------------------------------------------------------
        uint256 launchTime;
        {
            FounderPool fp = FounderPool(founderPoolAddr);
            if (address(fp.TSEA()) != tseaAddr) revert VerifyFailed("founderPool.TSEA");
            if (address(fp.WBNB()) != cfg.wbnb) revert VerifyFailed("founderPool.WBNB");
            if (address(fp.feeRouter()) != feeRouterAddr) revert VerifyFailed("founderPool.feeRouter");
            if (address(fp.founderLock()) != founderLockAddr) revert VerifyFailed("founderPool.founderLock");
            if (fp.founder() != cfg.founder) revert VerifyFailed("founderPool.founder");
            if (fp.burnEngine() != burnEngineAddr) revert VerifyFailed("founderPool.burnEngine");
            if (fp.strikePerTokenWei() != cfg.strikePerTokenWei) revert VerifyFailed("founderPool.strike");
            launchTime = fp.launchTime();
            if (launchTime == 0) revert VerifyFailed("founderPool.launchTime");
            if (fp.redeemRemaining() != REDEEM_AMOUNT) revert VerifyFailed("founderPool.redeemRemaining");
            if (fp.redeemExercised() != 0) revert VerifyFailed("founderPool.redeemExercised");
            if (fp.commitmentUnvested() != COMMITMENT_AMOUNT) revert VerifyFailed("founderPool.commitmentUnvested");
            if (fp.lastVestMonth() != 36) revert VerifyFailed("founderPool.lastVestMonth");
            if (
                fp.INITIAL_REDEEM() != REDEEM_AMOUNT || fp.INITIAL_COMMITMENT() != COMMITMENT_AMOUNT
                    || fp.REDEEM_CLIFF_MONTHS() != 12 || fp.REDEEM_EXERCISE_END() != 60
                    || fp.COMMITMENT_CLIFF_MONTHS() != 36 || fp.COMMITMENT_VEST_END() != 96
            ) revert VerifyFailed("founderPool schedule");
        }
        {
            FounderLock fl = FounderLock(founderLockAddr);
            if (address(fl.TSEA()) != tseaAddr) revert VerifyFailed("founderLock.TSEA");
            if (fl.founder() != cfg.founder) revert VerifyFailed("founderLock.founder");
            if (fl.pool() != founderPoolAddr) revert VerifyFailed("founderLock.pool");
            if (fl.launchTime() != launchTime) revert VerifyFailed("founderLock.launchTime");
            if (fl.redeemTotal() != 0 || fl.commitmentVested() != 0 || fl.redeemTrancheCount() != 0) {
                revert VerifyFailed("founderLock balances");
            }
            if (
                fl.CLIFF_MONTHS() != 12 || fl.VEST_MONTHS() != 48 || fl.COMMITMENT_CLIFF_MONTHS() != 36
                    || fl.MAX_REDEEM_TRANCHES() != 48 || fl.MAX_MONTHS() != 120
            ) revert VerifyFailed("founderLock schedule");
        }

        // --- BurnEngine immutables and initial state ---------------------------------------------
        {
            BurnEngine engine = BurnEngine(burnEngineAddr);
            if (address(engine.TSEA()) != tseaAddr) revert VerifyFailed("burnEngine.TSEA");
            if (address(engine.WBNB()) != cfg.wbnb) revert VerifyFailed("burnEngine.WBNB");
            if (address(engine.pool()) != poolAddr) revert VerifyFailed("burnEngine.pool");
            if (address(engine.swapRouter()) != cfg.swapRouter) revert VerifyFailed("burnEngine.swapRouter");
            if (address(engine.founderPool()) != founderPoolAddr) revert VerifyFailed("burnEngine.founderPool");
            if (engine.startTime() != launchTime) revert VerifyFailed("burnEngine.startTime");
            if (
                engine.epochDuration() != cfg.epochDuration || engine.twapWindow() != cfg.twapWindow
                    || engine.maxSettleDelay() != cfg.maxSettleDelay || engine.minSpend() != cfg.minSpend
                    || engine.spendBps() != cfg.spendBps || engine.maxSpendPerEpoch() != cfg.maxSpendPerEpoch
                    || engine.maxBuyPerEpoch() != cfg.maxBuyPerEpoch || engine.maxSlippageBps() != cfg.maxSlippageBps
                    || engine.maxTwapRiseTicks() != cfg.maxTwapRiseTicks
                    || engine.deadlineWindow() != cfg.deadlineWindow
            ) revert VerifyFailed("burnEngine params");
            if (engine.tickLower() != cfg.tickLower || engine.tickUpper() != cfg.tickUpper) {
                revert VerifyFailed("burnEngine range");
            }
            if (engine.tokenIsToken0() != (p.tsea < cfg.wbnb)) revert VerifyFailed("burnEngine.tokenIsToken0");
            if (engine.lastFinalizedEpoch() != 0) revert VerifyFailed("burnEngine.lastFinalizedEpoch");
            if (engine.lastTwapSet()) revert VerifyFailed("burnEngine.lastTwapSet");
        }
    }

    // --------------------------------------------------------------------------------------------
    // Deployment record JSON
    // --------------------------------------------------------------------------------------------

    /// @notice Builds the single-line deployment record JSON logged by `Deploy` as
    ///         `TIDESEAL_DEPLOY_RECORD_JSON` (and verified in `test/DeployScript.t.sol` with `vm.parseJson`).
    /// @dev One valid JSON object, opened once and closed once at the end; all values are public deployment
    ///      data (no keys or secrets). Large integers are encoded as decimal strings to avoid JSON number
    ///      precision loss; `chainId` is a JSON number and `tokenIsToken0` is a JSON boolean.
    function buildRecordJson(Bootstrap bootstrap, Bootstrap.DeployConfig memory cfg, bool tseaIsToken0)
        internal
        view
        returns (string memory json)
    {
        uint256 launchTime = FounderPool(bootstrap.founderPool()).launchTime();
        json = string.concat(
            "{",
            _jsonRaw("chainId", Strings.toString(block.chainid)),
            ",",
            _jsonString("launchTime", Strings.toString(launchTime)),
            ",",
            _jsonString("deployer", Strings.toHexString(bootstrap.deployer())),
            ",",
            _jsonString("bootstrap", Strings.toHexString(address(bootstrap))),
            ",",
            _jsonString("burnEngineDeployer", Strings.toHexString(cfg.burnEngineDeployer)),
            ",",
            _jsonString("tsea", Strings.toHexString(bootstrap.tsea())),
            ",",
            _jsonString("feeRouter", Strings.toHexString(bootstrap.feeRouter())),
            ",",
            _jsonString("founderPool", Strings.toHexString(bootstrap.founderPool())),
            ",",
            _jsonString("founderLock", Strings.toHexString(bootstrap.founderLock())),
            ",",
            _jsonString("feeVault", Strings.toHexString(bootstrap.feeVault())),
            ",",
            _jsonString("burnEngine", Strings.toHexString(bootstrap.burnEngine())),
            ",",
            _jsonString("pool", Strings.toHexString(bootstrap.pool())),
            ",",
            _jsonString("tokenId", Strings.toString(bootstrap.tokenId())),
            ",",
            _jsonRaw("tokenIsToken0", tseaIsToken0 ? "true" : "false")
        );
        json = string.concat(
            json,
            ",",
            _jsonString("wbnb", Strings.toHexString(cfg.wbnb)),
            ",",
            _jsonString("npm", Strings.toHexString(cfg.npm)),
            ",",
            _jsonString("swapRouter", Strings.toHexString(cfg.swapRouter)),
            ",",
            _jsonString("opsVault", Strings.toHexString(cfg.opsVault)),
            ",",
            _jsonString("bountyVault", Strings.toHexString(cfg.bountyVault)),
            ",",
            _jsonString("communityVault", Strings.toHexString(cfg.communityVault)),
            ",",
            _jsonString("founder", Strings.toHexString(cfg.founder)),
            ",",
            _jsonString("strikePerTokenWei", Strings.toString(cfg.strikePerTokenWei)),
            ",",
            _jsonString("sqrtPriceX96", Strings.toString(uint256(cfg.sqrtPriceX96))),
            ",",
            _jsonString("expectedTick", Strings.toStringSigned(int256(cfg.expectedTick))),
            ",",
            _jsonString("tickLower", Strings.toStringSigned(int256(cfg.tickLower))),
            ",",
            _jsonString("tickUpper", Strings.toStringSigned(int256(cfg.tickUpper)))
        );
        json = string.concat(
            json,
            ",",
            _jsonString("epochDuration", Strings.toString(cfg.epochDuration)),
            ",",
            _jsonString("twapWindow", Strings.toString(cfg.twapWindow)),
            ",",
            _jsonString("maxSettleDelay", Strings.toString(cfg.maxSettleDelay)),
            ",",
            _jsonString("minSpend", Strings.toString(cfg.minSpend)),
            ",",
            _jsonString("spendBps", Strings.toString(cfg.spendBps)),
            ",",
            _jsonString("maxSpendPerEpoch", Strings.toString(cfg.maxSpendPerEpoch)),
            ",",
            _jsonString("maxBuyPerEpoch", Strings.toString(cfg.maxBuyPerEpoch)),
            ",",
            _jsonString("maxSlippageBps", Strings.toString(cfg.maxSlippageBps)),
            ",",
            _jsonString("maxTwapRiseTicks", Strings.toStringSigned(cfg.maxTwapRiseTicks)),
            ",",
            _jsonString("deadlineWindow", Strings.toString(cfg.deadlineWindow)),
            "}"
        );
    }

    function _jsonString(string memory key, string memory value) private pure returns (string memory) {
        return string.concat('"', key, '":"', value, '"');
    }

    function _jsonRaw(string memory key, string memory rawValue) private pure returns (string memory) {
        return string.concat('"', key, '":', rawValue);
    }
}
