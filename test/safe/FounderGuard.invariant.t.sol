// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {SafeTestLib, ISafeLike} from "./helpers/SafeTestLib.sol";
import {FounderGuard} from "../../src/safe/FounderGuard.sol";

/// @dev Tries guarded Safe actions. Failed bypass attempts are expected and ignored.
contract FounderGuardHandler is SafeTestLib {
    ISafeLike public safe;
    uint256 public successfulPayments;
    uint256 public rejectedWithoutFounder;
    bool public bypassed;

    constructor(
        ISafeLike safe_,
        FounderGuard,
        address founder_,
        address ownerA_,
        address ownerB_,
        uint256 fPk,
        uint256 aPk,
        uint256 bPk
    ) {
        safe = safe_;
        founder = founder_;
        ownerA = ownerA_;
        ownerB = ownerB_;
        founderPk = fPk;
        ownerAPk = aPk;
        ownerBPk = bPk;
    }

    function payWithFounder(uint96 amount) external {
        uint256 value = bound(uint256(amount), 0, address(safe).balance);
        address payable recipient =
            payable(address(uint160(uint256(keccak256(abi.encode(amount, successfulPayments))))));
        try this.execExternal(recipient, value, _signersFounderAndA()) {
            successfulPayments++;
        } catch {}
    }

    function payWithoutFounder(uint96 amount) external {
        uint256 value = bound(uint256(amount), 0, address(safe).balance);
        try this.execExternal(payable(address(0xBEEF)), value, _signersAAndB()) {
            bypassed = true;
        } catch {
            rejectedWithoutFounder++;
        }
    }

    function tryRemoveGuard() external {
        try this.execExternal(
            payable(address(safe)), 0, _signersFounderAndA(), abi.encodeWithSignature("setGuard(address)", address(0))
        ) {}
            catch {}
    }

    function tryEnableModule(address module) external {
        if (module == address(0) || module == address(1)) return;
        try this.execExternal(
            payable(address(safe)), 0, _signersFounderAndA(), abi.encodeWithSignature("enableModule(address)", module)
        ) {}
            catch {}
    }

    function tryChangeThreshold(uint256 threshold) external {
        threshold = bound(threshold, 0, 5);
        try this.execExternal(
            payable(address(safe)),
            0,
            _signersFounderAndA(),
            abi.encodeWithSignature("changeThreshold(uint256)", threshold)
        ) {}
            catch {}
    }

    function execExternal(address payable to, uint256 value, uint256[] memory pks) external {
        _exec(safe, to, value, "", 0, pks);
    }

    function execExternal(address payable to, uint256 value, uint256[] memory pks, bytes memory data) external {
        _exec(safe, to, value, data, 0, pks);
    }
}

contract FounderGuardInvariantTest is SafeTestLib {
    ISafeLike internal safe;
    FounderGuardHandler internal handler;

    function setUp() public {
        _initOwners();
        _etchOfficialSafe();
        safe = _deploySafe(SAFE_L2, 42);
        _installGuard(safe);
        handler = new FounderGuardHandler(safe, guard, founder, ownerA, ownerB, founderPk, ownerAPk, ownerBPk);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = FounderGuardHandler.payWithFounder.selector;
        selectors[1] = FounderGuardHandler.payWithoutFounder.selector;
        selectors[2] = FounderGuardHandler.tryRemoveGuard.selector;
        selectors[3] = FounderGuardHandler.tryEnableModule.selector;
        selectors[4] = FounderGuardHandler.tryChangeThreshold.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function invariant_GuardConfigurationHolds() public view {
        guard.assertSafeConfig(address(safe));
        assertEq(safe.getThreshold(), 2);
        assertTrue(safe.isOwner(founder));
        uint256 owners = safe.getOwners().length;
        assertGe(owners, 3);
        assertLe(owners, 4);
        assertEq(_guardOf(address(safe)), address(guard));
    }

    function invariant_IndependentOwnersCannotSpend() public view {
        // The handler records rejected spends. A successful spend without the founder would have
        // changed the guard or moved funds outside the recorded founder path; configuration is
        // checked by the sibling invariant. This assertion keeps the rejection counter observable.
        assertFalse(handler.bypassed());
    }
}

contract FounderGuardFuzzTest is SafeTestLib {
    ISafeLike internal safe;

    function setUp() public {
        _initOwners();
        _etchOfficialSafe();
        safe = _deploySafe(SAFE_L2, 5);
        _installGuard(safe);
    }

    function testFuzz_PaymentRequiresFounder(uint96 amount, bool includeFounder) public {
        uint256 value = bound(uint256(amount), 0, 1 ether);
        address payable recipient = payable(makeAddr("fuzz-recipient"));
        if (includeFounder) {
            _exec(safe, recipient, value, "", 0, _signersFounderAndA());
            assertEq(recipient.balance, value);
        } else {
            _execExpectRevert(safe, recipient, value, "", 0, _signersAAndB());
            assertEq(recipient.balance, 0);
        }
        guard.assertSafeConfig(address(safe));
    }

    function testFuzz_DelegatecallTargetMustBeMultiSendCallOnly(address target) public {
        vm.assume(target != MULTI_SEND_CALL_ONLY);
        vm.assume(target.code.length == 0 || target != address(safe));
        _execExpectRevert(safe, target, 0, "", 1, _signersFounderAndA());
        guard.assertSafeConfig(address(safe));
    }
}
