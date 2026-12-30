// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../src/TSEA.sol";
import {FounderPool} from "../src/FounderPool.sol";
import {FounderLock} from "../src/FounderLock.sol";
import {MockWETH} from "./mocks/MockWETH.sol";
import {MockFeeRouter} from "./mocks/MockFeeRouter.sol";

contract FounderPoolTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockFeeRouter internal router;
    FounderPool internal pool;
    FounderLock internal lock;

    address internal founder;
    address internal engine;
    address internal alice;

    uint256 internal constant T0 = 30_000_000e18;
    uint256 internal constant K0 = 20_000_000e18;
    uint256 internal constant MONTH = 30 days;
    uint256 internal constant STRIKE = 1e12; // wei BNB per 1 whole TSEA (1e18 token wei)
    uint256 internal launch;

    function setUp() public {
        founder = makeAddr("founder");
        engine = makeAddr("engine");
        alice = makeAddr("alice");

        launch = 1_000_000;
        vm.warp(launch);

        token = new TSEA();
        wbnb = new MockWETH();
        router = new MockFeeRouter();

        uint256 n = vm.getNonce(address(this));
        address predictedPool = vm.computeCreateAddress(address(this), n);
        address predictedLock = vm.computeCreateAddress(address(this), n + 1);

        pool = new FounderPool(
            address(token), address(wbnb), address(router), predictedLock, founder, engine, launch, STRIKE
        );
        lock = new FounderLock(address(token), founder, predictedPool, launch);
        assertEq(address(pool), predictedPool);
        assertEq(address(lock), predictedLock);

        token.transfer(address(pool), T0 + K0);
    }

    function _warpMonth(uint256 m) internal {
        vm.warp(launch + m * MONTH);
    }

    function test_InitialState() public view {
        assertEq(pool.tebusRemaining(), T0);
        assertEq(pool.komitmenUnvested(), K0);
        assertEq(pool.lastVestMonth(), 0);
        assertEq(pool.month(), 0);
        assertEq(token.balanceOf(address(pool)), T0 + K0);
    }

    function test_SyncAtMonth12MovesKomitmenToLock() public {
        _warpMonth(12);

        vm.prank(alice);
        pool.sync();

        assertEq(pool.lastVestMonth(), 12);
        assertApproxEqAbs(pool.komitmenUnvested(), 18_000_000e18, 1e12);
        assertApproxEqAbs(lock.komitmenVested(), 2_000_000e18, 1e12);
        assertEq(pool.tebusRemaining(), T0);
        assertEq(token.balanceOf(address(pool)), pool.tebusRemaining() + pool.komitmenUnvested());
        assertEq(token.balanceOf(address(lock)), lock.komitmenVested());

        uint256 kBefore = pool.komitmenUnvested();
        pool.sync();
        assertEq(pool.komitmenUnvested(), kBefore);
        assertEq(pool.lastVestMonth(), 12);
    }

    function test_KomitmenLockedUntilMonth24() public {
        _warpMonth(23);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimKomitmen();

        pool.sync();
        assertApproxEqAbs(lock.komitmenVested(), (K0 * 23) / 120, 1e12);
        assertEq(lock.claimableKomitmen(), 0);

        _warpMonth(24);
        vm.prank(founder);
        lock.claimKomitmen();

        uint256 claimed = token.balanceOf(founder);
        assertApproxEqAbs(claimed, (K0 * 24) / 120, 1e12);
        assertEq(lock.komitmenClaimed(), claimed);
        assertEq(lock.claimableKomitmen(), 0);
        assertEq(token.balanceOf(address(pool)), pool.tebusRemaining() + pool.komitmenUnvested());
    }

    function test_ExerciseTebusQuotaPaymentAndLock() public {
        uint256 quota = T0 / 120;
        uint256 cost = (quota * STRIKE) / 1e18;
        vm.deal(founder, 10 ether);
        vm.deal(alice, 1 ether);

        vm.prank(alice);
        vm.expectRevert(FounderPool.OnlyFounder.selector);
        pool.exerciseTebus{value: cost}(1e18);

        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseTebus{value: cost}(quota + 1);

        vm.prank(founder);
        vm.expectRevert(FounderPool.BadValue.selector);
        pool.exerciseTebus{value: cost - 1}(quota);

        vm.prank(founder);
        pool.exerciseTebus{value: cost}(quota);

        assertEq(pool.tebusRemaining(), T0 - quota);
        assertEq(lock.tebusTotal(), quota);
        assertEq(token.balanceOf(address(lock)), quota);
        assertEq(wbnb.balanceOf(address(router)), cost);
        assertEq(router.routeCalls(), 1);
        assertEq(token.balanceOf(address(pool)), pool.tebusRemaining() + pool.komitmenUnvested());

        // same month: the monthly cap was already fully used, so no further exercise is allowed
        vm.prank(founder);
        vm.expectRevert(FounderPool.OverQuota.selector);
        pool.exerciseTebus{value: cost}(1e18);

        // next month: new cap from remaining Tebus / remaining months
        _warpMonth(1);
        uint256 quotaNext = (T0 - quota) / 119;
        uint256 costNext = (quotaNext * STRIKE) / 1e18;
        vm.prank(founder);
        pool.exerciseTebus{value: costNext}(quotaNext);
        assertEq(pool.tebusRemaining(), T0 - quota - quotaNext);
        assertEq(lock.tebusTotal(), quota + quotaNext);
    }

    function test_TebusVestingFollowsLaunchDate() public {
        uint256 quota = T0 / 120;
        uint256 cost = (quota * STRIKE) / 1e18;
        vm.deal(founder, 10 ether);
        vm.prank(founder);
        pool.exerciseTebus{value: cost}(quota);

        _warpMonth(12);
        assertEq(lock.claimableTebus(), 0);
        vm.prank(founder);
        vm.expectRevert(FounderLock.NothingToClaim.selector);
        lock.claimTebus();

        _warpMonth(13);
        uint256 c1 = lock.claimableTebus();
        assertEq(c1, (quota * 1) / 48);
        vm.prank(founder);
        lock.claimTebus();
        assertEq(lock.tebusReleased(), c1);

        _warpMonth(24);
        uint256 entitled = (quota * 12) / 48;
        assertEq(lock.tebusEntitlement(), entitled);
        uint256 c2 = lock.claimableTebus();
        assertEq(c2, entitled - c1);
        vm.prank(founder);
        lock.claimTebus();
        assertEq(lock.tebusReleased(), entitled);

        _warpMonth(60);
        vm.prank(founder);
        lock.claimTebus();
        assertEq(lock.tebusReleased(), quota);

        _warpMonth(61);
        assertEq(lock.claimableTebus(), 0);
    }

    function test_ExerciseAtMonth24IsImmediately25PercentVested() public {
        _warpMonth(24);
        uint256 quota = T0 / (120 - 24);
        uint256 cost = (quota * STRIKE) / 1e18;
        vm.deal(founder, 10 ether);

        vm.prank(founder);
        pool.exerciseTebus{value: cost}(quota);

        assertEq(lock.claimableTebus(), (quota * 12) / 48);
    }

    function test_OnProtocolBurnHaircutMatchesFormula() public {
        _warpMonth(12);
        pool.sync();

        uint256 t = pool.tebusRemaining();
        uint256 k = pool.komitmenUnvested();
        uint256 p = t + k;
        uint256 lockBalBefore = token.balanceOf(address(lock));
        uint256 s = token.totalSupply();
        uint256 b = 5_000_000e18;

        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        uint256 xExp = (p * b) / (s - p);
        uint256 xTExp = (xExp * t) / p;
        uint256 xKExp = xExp - xTExp;

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.tebusRemaining(), t - xTExp);
        assertEq(pool.komitmenUnvested(), k - xKExp);
        assertEq(token.totalSupply(), s - b - xExp);
        assertEq(token.balanceOf(address(pool)), pool.tebusRemaining() + pool.komitmenUnvested());
        assertEq(token.balanceOf(address(lock)), lockBalBefore);

        uint256 ratioAfter = (token.balanceOf(address(pool)) * 1e18) / token.totalSupply();
        uint256 ratioBefore = (p * 1e18) / s;
        assertApproxEqAbs(ratioAfter, ratioBefore, 10);
    }

    function test_OnProtocolBurnRevertsForNonEngine() public {
        _warpMonth(1);
        uint256 s = token.totalSupply() + 1e18;
        vm.prank(alice);
        vm.expectRevert(FounderPool.OnlyBurnEngine.selector);
        pool.onProtocolBurn(1e18, s);
    }

    function test_OnProtocolBurnSyncsVestingBeforeHaircut() public {
        _warpMonth(13);
        uint256 s = token.totalSupply();
        uint256 b = 1_000_000e18;

        token.transfer(engine, b);
        vm.prank(engine);
        token.burn(b);

        vm.prank(engine);
        pool.onProtocolBurn(b, s);

        assertEq(pool.lastVestMonth(), 13);
        assertApproxEqAbs(lock.komitmenVested(), (K0 * 13) / 120, 1e12);
        assertEq(token.balanceOf(address(pool)), pool.tebusRemaining() + pool.komitmenUnvested());
        assertEq(token.balanceOf(address(lock)), lock.komitmenVested());
    }

    function test_BurnExpiredTebusAtMonth120() public {
        _warpMonth(119);
        vm.expectRevert(FounderPool.NotExpired.selector);
        pool.burnExpiredTebus();

        _warpMonth(120);
        uint256 supplyBefore = token.totalSupply();
        uint256 tBefore = pool.tebusRemaining();

        vm.prank(alice);
        pool.burnExpiredTebus();

        assertEq(pool.tebusRemaining(), 0);
        assertEq(pool.komitmenUnvested(), 0);
        assertApproxEqAbs(lock.komitmenVested(), K0, 1e12);
        assertEq(token.totalSupply(), supplyBefore - tBefore);
        assertEq(token.balanceOf(address(pool)), 0);

        vm.prank(founder);
        vm.expectRevert(FounderPool.WindowClosed.selector);
        pool.exerciseTebus(1);
    }

    function test_VoluntaryBurnDoesNotChangePool() public {
        token.transfer(alice, 1_000e18);
        vm.prank(alice);
        token.burn(1_000e18);

        assertEq(pool.tebusRemaining(), T0);
        assertEq(pool.komitmenUnvested(), K0);
        assertEq(pool.lastVestMonth(), 0);
    }
}
