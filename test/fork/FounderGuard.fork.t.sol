// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {SafeTestLib, ISafeLike} from "../safe/helpers/SafeTestLib.sol";
import {FounderGuard} from "../../src/safe/FounderGuard.sol";

/// @notice Fork tests against the live Safe 1.5.0 singleton and proxy factory on BNB Chain.
/// @dev Skipped unless RUN_FORK_TESTS is set. NOT AUDITED.
///      RUN_FORK_TESTS=1 BSC_RPC_URL=https://bsc-dataseed.binance.org \
///        forge test --match-path "test/fork/FounderGuard.fork.t.sol" -vv
contract FounderGuardForkTest is SafeTestLib {
    ISafeLike internal safe;

    function setUp() public {
        if (!vm.envOr("RUN_FORK_TESTS", false)) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(vm.envString("BSC_RPC_URL"));
        _initOwners();
        safe = _deploySafe(SAFE_L2, uint256(keccak256(abi.encode(block.number, address(this)))));
        _installGuard(safe);
    }

    function test_ForkLiveSafeL2VersionAndCode() public view {
        assertEq(safe.VERSION(), "1.5.0");
        assertGt(SAFE_L2.code.length, 0);
        assertGt(FACTORY.code.length, 0);
        assertGt(FALLBACK_HANDLER.code.length, 0);
        assertGt(MULTI_SEND_CALL_ONLY.code.length, 0);
    }

    function test_ForkPaymentRequiresFounder() public {
        address payable recipient = payable(makeAddr("fork-recipient"));
        _exec(safe, recipient, 0.01 ether, "", 0, _signersFounderAndA());
        assertEq(recipient.balance, 0.01 ether);
        _execExpectRevert(safe, recipient, 0.01 ether, "", 0, _signersAAndB());
    }

    function test_ForkBypassSetGuardDelegatecallModuleFallbackOwnerThreshold() public {
        _execExpectRevert(
            safe, address(safe), 0, abi.encodeWithSignature("setGuard(address)", address(0)), 0, _signersFounderAndA()
        );

        GuardSlotWiperBypass wiper = new GuardSlotWiperBypass();
        _execExpectRevert(safe, address(wiper), 0, abi.encodeWithSignature("wipe()"), 1, _signersFounderAndA());

        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("enableModule(address)", makeAddr("module")),
            0,
            _signersFounderAndA()
        );
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("setFallbackHandler(address)", address(0xBEEF)),
            0,
            _signersFounderAndA()
        );
        _execExpectRevert(
            safe, address(safe), 0, abi.encodeWithSignature("changeThreshold(uint256)", 1), 0, _signersFounderAndA()
        );

        bytes memory inner = abi.encodeWithSignature("setGuard(address)", address(0));
        bytes memory packed = abi.encodePacked(uint8(0), address(safe), uint256(0), inner.length, inner);
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", packed);
        _execExpectRevert(safe, MULTI_SEND_CALL_ONLY, 0, data, 1, _signersFounderAndA());

        guard.assertSafeConfig(address(safe));
        assertEq(_guardOf(address(safe)), address(guard));
    }

    function test_ForkL1SingletonStillGuarded() public {
        ISafeLike l1 = _deploySafe(SAFE_L1, uint256(keccak256("l1")));
        _installGuard(l1);
        assertEq(l1.VERSION(), "1.5.0");
        address payable recipient = payable(makeAddr("fork-l1"));
        _exec(l1, recipient, 0.01 ether, "", 0, _signersFounderAndA());
        _execExpectRevert(
            l1, address(l1), 0, abi.encodeWithSignature("setGuard(address)", address(0)), 0, _signersFounderAndA()
        );
    }

    function test_ForkApproveHashPathRequiresFounderApproval() public {
        address payable recipient = payable(makeAddr("fork-approve"));
        bytes32 txHash =
            safe.getTransactionHash(recipient, 0.02 ether, "", 0, 0, 0, 0, address(0), address(0), safe.nonce());
        vm.prank(ownerA);
        safe.approveHash(txHash);
        vm.prank(ownerB);
        safe.approveHash(txHash);
        bytes memory signatures = _concatSorted(_approvedHashSig(ownerA), ownerA, _approvedHashSig(ownerB), ownerB);
        vm.expectRevert(FounderGuard.FounderSignatureRequired.selector);
        safe.execTransaction(recipient, 0.02 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);

        vm.prank(founder);
        safe.approveHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerAPk, txHash);
        bytes memory ownerSig = abi.encodePacked(r, s, v);
        signatures = _concatSorted(_approvedHashSig(founder), founder, ownerSig, ownerA);
        safe.execTransaction(recipient, 0.02 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);
        assertEq(recipient.balance, 0.02 ether);
    }
}

contract GuardSlotWiperBypass {
    function wipe() external {
        bytes32 slot = 0x4a204f620c8c5ccdca3fd54d003badd85ba500436a431f0cbda4f558c93c34c8;
        assembly ("memory-safe") {
            sstore(slot, 0)
        }
    }
}
