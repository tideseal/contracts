// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {TSEA} from "../../src/TSEA.sol";
import {FeeRouter} from "../../src/FeeRouter.sol";
import {FounderPool} from "../../src/FounderPool.sol";
import {FounderLock} from "../../src/FounderLock.sol";
import {MockWETH} from "../mocks/MockWETH.sol";
import {MockFeeRouter} from "../mocks/MockFeeRouter.sol";

/// @dev Stateful handler for FeeRouter.route(). Each call wraps new WBNB from its own ETH,
///      sends random TSEA/WBNB to the router, and records ghost totals.
contract FeeRouterHandler is Test {
    TSEA public immutable token;
    MockWETH public immutable wbnb;
    FeeRouter public immutable router;
    address public immutable engine;
    address public immutable ops;
    address public immutable bounty;
    address public immutable community;

    uint256 public ghostWbnbRouted;
    uint256 public ghostTseaBurned;
    uint256 public ghostToEngine;
    uint256 public ghostToOps;
    uint256 public ghostToBounty;
    uint256 public ghostToCommunity;

    constructor(
        TSEA token_,
        MockWETH wbnb_,
        FeeRouter router_,
        address engine_,
        address ops_,
        address bounty_,
        address community_
    ) {
        token = token_;
        wbnb = wbnb_;
        router = router_;
        engine = engine_;
        ops = ops_;
        bounty = bounty_;
        community = community_;
    }

    function route(uint96 wbnbSeed, uint96 tseaSeed) external {
        uint256 w = uint256(wbnbSeed) % 5 ether;
        if (w > address(this).balance) w = address(this).balance;
        if (w > 0) {
            wbnb.deposit{value: w}();
            wbnb.transfer(address(router), w);
        }
        uint256 tBal = token.balanceOf(address(this));
        uint256 t = uint256(tseaSeed) % (tBal + 1);
        if (t > 0) token.transfer(address(router), t);

        uint256 e0 = wbnb.balanceOf(engine);
        uint256 o0 = wbnb.balanceOf(ops);
        uint256 b0 = wbnb.balanceOf(bounty);
        uint256 c0 = wbnb.balanceOf(community);

        router.route();

        ghostWbnbRouted += w;
        ghostTseaBurned += t;
        ghostToEngine += wbnb.balanceOf(engine) - e0;
        ghostToOps += wbnb.balanceOf(ops) - o0;
        ghostToBounty += wbnb.balanceOf(bounty) - b0;
        ghostToCommunity += wbnb.balanceOf(community) - c0;
    }
}

contract FeeRouterInvariantTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockWETH internal engine;
    FeeRouter internal router;
    FeeRouterHandler internal handler;
    address internal ops;
    address internal bounty;
    address internal community;
    uint256 internal initialSupply;

    function setUp() public {
        token = new TSEA();
        wbnb = new MockWETH();
        engine = new MockWETH(); // only needs code for FeeRouter's code.length check
        ops = makeAddr("ops");
        bounty = makeAddr("bounty");
        community = makeAddr("community");
        router = new FeeRouter(address(token), address(wbnb), address(engine), ops, bounty, community);
        handler = new FeeRouterHandler(token, wbnb, router, address(engine), ops, bounty, community);

        initialSupply = token.totalSupply();
        token.transfer(address(handler), 100_000_000e18);
        vm.deal(address(handler), 10_000 ether);

        targetContract(address(handler));
    }

    function invariant_FeeRouterConservation() public view {
        // Router never keeps balances after route().
        assertEq(token.balanceOf(address(router)), 0, "router TSEA not empty");
        assertEq(wbnb.balanceOf(address(router)), 0, "router WBNB not empty");

        // WBNB is conserved across the four recipients.
        assertEq(
            wbnb.balanceOf(address(engine)) + wbnb.balanceOf(ops) + wbnb.balanceOf(bounty) + wbnb.balanceOf(community),
            handler.ghostWbnbRouted(),
            "WBNB not conserved"
        );
        assertEq(
            handler.ghostToEngine() + handler.ghostToOps() + handler.ghostToBounty() + handler.ghostToCommunity(),
            handler.ghostWbnbRouted(),
            "ghost split mismatch"
        );

        // Per-call floors: ops/bounty/community are floored, engine gets the remainder.
        assertLe(handler.ghostToOps(), (handler.ghostWbnbRouted() * 500) / 10_000, "ops above 5%");
        assertLe(handler.ghostToBounty(), (handler.ghostWbnbRouted() * 300) / 10_000, "bounty above 3%");
        assertLe(handler.ghostToCommunity(), (handler.ghostWbnbRouted() * 200) / 10_000, "community above 2%");
        assertEq(
            handler.ghostToEngine(),
            handler.ghostWbnbRouted() - handler.ghostToOps() - handler.ghostToBounty() - handler.ghostToCommunity(),
            "engine must absorb rounding dust"
        );

        // TSEA is only burned, never minted.
        assertEq(token.totalSupply(), initialSupply - handler.ghostTseaBurned(), "TSEA supply mismatch");
    }
}

/// @dev Stateful handler for FounderPool / FounderLock: warps time, syncs, exercises Redeem,
///      simulates BurnEngine buyback burns (burns its own stash then calls onProtocolBurn), and claims.
contract FounderPoolHandler is Test {
    TSEA public immutable token;
    FounderPool public immutable pool;
    FounderLock public immutable lock;
    address public immutable founder;
    address public immutable engine;

    uint256 public ghostEngineBurned;

    constructor(TSEA token_, FounderPool pool_, FounderLock lock_, address founder_, address engine_) {
        token = token_;
        pool = pool_;
        lock = lock_;
        founder = founder_;
        engine = engine_;
    }

    receive() external payable {}

    function warp(uint32 daysJump) external {
        // 0..45 days per call; repeated calls can reach month 120.
        vm.warp(block.timestamp + (uint256(daysJump) % 45) * 1 days);
    }

    function sync() external {
        pool.sync();
    }

    function burnEngine(uint96 bSeed) external {
        uint256 supplyBefore = token.totalSupply();
        uint256 p = pool.redeemRemaining() + pool.commitmentUnvested();
        uint256 stash = token.balanceOf(address(this));
        if (p == 0 || supplyBefore <= p + 1 || stash == 0) return;

        uint256 maxB = supplyBefore - p - 1;
        if (maxB > stash) maxB = stash;
        if (maxB > 5_000_000e18) maxB = 5_000_000e18; // maxBuyPerEpoch
        uint256 b = uint256(bSeed) % (maxB + 1);
        if (b == 0) return;

        token.burn(b);
        vm.prank(engine);
        pool.onProtocolBurn(b, supplyBefore);
        ghostEngineBurned += b;
    }

    function exercise(uint96 amountSeed) external {
        uint256 m = pool.month();
        if (m >= pool.MAX_MONTHS()) return;
        uint256 t = pool.redeemRemaining();
        if (t == 0) return;

        uint256 remainingCap;
        if (pool.monthCapMonth() != m) {
            remainingCap = t / (pool.MAX_MONTHS() - m);
        } else {
            uint256 snap = pool.monthCap();
            uint256 used = pool.exercisedInMonth();
            if (snap <= used) return;
            remainingCap = snap - used;
        }
        if (remainingCap > t) remainingCap = t;
        if (remainingCap == 0) return;

        uint256 amount = uint256(amountSeed) % (remainingCap + 1);
        if (amount == 0) return;
        uint256 cost = (amount * pool.strikePerTokenWei()) / 1e18;
        // Fund the pranked founder for this call.
        vm.deal(founder, cost);
        vm.prank(founder);
        pool.exerciseRedeem{value: cost}(amount);
    }

    function burnExpired() external {
        if (pool.month() >= pool.MAX_MONTHS()) pool.burnExpiredRedeem();
    }

    function claim() external {
        if (lock.claimableCommitment() > 0) {
            vm.prank(founder);
            lock.claimCommitment();
        }
        if (lock.claimableRedeem() > 0) {
            vm.prank(founder);
            lock.claimRedeem();
        }
    }
}

contract FounderPoolInvariantTest is Test {
    TSEA internal token;
    MockWETH internal wbnb;
    MockFeeRouter internal router;
    FounderPool internal pool;
    FounderLock internal lock;
    FounderPoolHandler internal handler;

    address internal founder;
    address internal engine;
    uint256 internal constant T0 = 30_000_000e18;
    uint256 internal constant K0 = 20_000_000e18;
    uint256 internal constant STRIKE = 1e12;
    uint256 internal launch;
    uint256 internal initialSupply;

    function setUp() public {
        founder = makeAddr("founder");
        engine = makeAddr("engine");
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
        handler = new FounderPoolHandler(token, pool, lock, founder, engine);
        token.transfer(address(handler), 100_000_000e18); // simulated BurnEngine buyback stash
        vm.deal(address(handler), 10_000 ether); // pays Redeem cost on behalf of pranked founder

        initialSupply = token.totalSupply();
        targetContract(address(handler));
    }

    function invariant_PoolSolvency() public view {
        assertEq(
            token.balanceOf(address(pool)),
            pool.redeemRemaining() + pool.commitmentUnvested(),
            "FounderPool balance != T + K"
        );
        assertLe(pool.redeemRemaining(), T0, "redeemRemaining > initial");
        assertLe(pool.commitmentUnvested(), K0, "commitmentUnvested > initial");
    }

    function invariant_LockAccounting() public view {
        assertEq(
            token.balanceOf(address(lock)),
            lock.redeemTotal() + lock.commitmentVested() - lock.redeemReleased() - lock.commitmentClaimed(),
            "FounderLock balance != ledger"
        );
        assertLe(lock.redeemReleased(), lock.redeemTotal(), "redeemReleased > total");
        assertLe(lock.commitmentClaimed(), lock.commitmentVested(), "commitmentClaimed > vested");
        assertLe(lock.redeemTotal(), T0, "redeemTotal > initial");
        assertLe(lock.commitmentVested(), K0, "commitmentVested > initial");
    }

    function invariant_SupplyAndVestingMonotonic() public view {
        assertLe(token.totalSupply(), initialSupply, "supply increased");
        assertLe(pool.lastVestMonth(), pool.MAX_MONTHS(), "lastVestMonth > 120");
        assertLe(lock.commitmentVested() + pool.commitmentUnvested(), K0, "commitment total grew");
    }
}
