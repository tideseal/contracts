// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {
    SafeTestLib,
    ISafeLike,
    AcceptAll1271,
    GuardSlotWiper,
    DrainModule,
    IModuleSafe
} from "./helpers/SafeTestLib.sol";
import {FounderGuard} from "../../src/safe/FounderGuard.sol";

/// @notice Unit and bypass tests against locally etched official Safe 1.5.0 bytecode.
/// @dev NOT AUDITED. Covers SafeL2, the singleton Safe{Wallet} uses on BNB Chain, plus the L1 Safe singleton.
contract FounderGuardTest is SafeTestLib {
    ISafeLike internal safe;

    function setUp() public {
        _initOwners();
        _etchOfficialSafe();
        safe = _deploySafe(SAFE_L2, 1);
        _installGuard(safe);
    }

    function test_ConstructorRejectsZeroFounder() public {
        vm.expectRevert(FounderGuard.ZeroFounder.selector);
        new FounderGuard(address(0));
    }

    function test_SupportsGuardInterfaces() public view {
        assertTrue(guard.supportsInterface(0x01ffc9a7));
        assertTrue(guard.supportsInterface(0xe6d7a83a));
        assertTrue(guard.supportsInterface(0x58401ed8));
        assertFalse(guard.supportsInterface(0xffffffff));
        assertEq(guard.founder(), founder);
    }

    function test_SafeVersionIs150() public view {
        assertEq(safe.VERSION(), "1.5.0");
        assertEq(safe.getThreshold(), 2);
        assertTrue(safe.isOwner(founder));
        assertEq(_singletonOf(address(safe)), SAFE_L2);
    }

    function test_PaymentSucceedsWithFounderAndOneOwner() public {
        address payable recipient = payable(makeAddr("recipient"));
        uint256 beforeBal = recipient.balance;
        _exec(safe, recipient, 1 ether, "", 0, _signersFounderAndA());
        assertEq(recipient.balance, beforeBal + 1 ether);
        guard.assertSafeConfig(address(safe));
    }

    function test_PaymentRevertsWithoutFounderSignature() public {
        address payable recipient = payable(makeAddr("recipient"));
        _execExpectRevert(safe, recipient, 1 ether, "", 0, _signersAAndB());
        assertEq(recipient.balance, 0);
        assertEq(address(safe).balance, 10 ether);
    }

    function test_FounderSignatureAloneIsNotEnough() public {
        uint256[] memory pks = new uint256[](1);
        pks[0] = founderPk;
        address payable recipient = payable(makeAddr("recipient"));
        _execExpectRevert(safe, recipient, 1 ether, "", 0, pks);
    }

    function test_EthSignFounderSignatureAccepted() public {
        address payable recipient = payable(makeAddr("recipient"));
        bytes32 txHash =
            safe.getTransactionHash(recipient, 0.2 ether, "", 0, 0, 0, 0, address(0), address(0), safe.nonce());
        uint256[] memory pks = _signersFounderAndA();
        bytes memory signatures = _signHash(txHash, pks, true);
        safe.execTransaction(recipient, 0.2 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);
        assertEq(recipient.balance, 0.2 ether);
    }

    function test_ApproveHashCountsAsFounderSignature() public {
        address payable recipient = payable(makeAddr("recipient"));
        bytes32 txHash =
            safe.getTransactionHash(recipient, 0.3 ether, "", 0, 0, 0, 0, address(0), address(0), safe.nonce());
        vm.prank(founder);
        safe.approveHash(txHash);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerAPk, txHash);
        bytes memory ownerSig = abi.encodePacked(r, s, v);
        bytes memory founderSig = _approvedHashSig(founder);
        bytes memory signatures = _concatSorted(founderSig, founder, ownerSig, ownerA);
        safe.execTransaction(recipient, 0.3 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);
        assertEq(recipient.balance, 0.3 ether);
    }

    function test_MsgSenderApprovedHashCountsWhenFounderExecutes() public {
        address payable recipient = payable(makeAddr("recipient"));
        bytes32 txHash =
            safe.getTransactionHash(recipient, 0.4 ether, "", 0, 0, 0, 0, address(0), address(0), safe.nonce());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerAPk, txHash);
        bytes memory ownerSig = abi.encodePacked(r, s, v);
        bytes memory founderSig = _approvedHashSig(founder);
        bytes memory signatures = _concatSorted(founderSig, founder, ownerSig, ownerA);
        vm.prank(founder);
        safe.execTransaction(recipient, 0.4 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);
        assertEq(recipient.balance, 0.4 ether);
    }

    function test_ApprovedHashWithoutFounderReverts() public {
        address payable recipient = payable(makeAddr("recipient"));
        bytes32 txHash =
            safe.getTransactionHash(recipient, 0.4 ether, "", 0, 0, 0, 0, address(0), address(0), safe.nonce());
        vm.prank(ownerA);
        safe.approveHash(txHash);
        vm.prank(ownerB);
        safe.approveHash(txHash);
        bytes memory signatures = _concatSorted(_approvedHashSig(ownerA), ownerA, _approvedHashSig(ownerB), ownerB);
        vm.expectRevert(FounderGuard.FounderSignatureRequired.selector);
        safe.execTransaction(recipient, 0.4 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);
    }

    function test_ExtraFounderSignaturePastThresholdDoesNotCount() public {
        address payable recipient = payable(makeAddr("recipient"));
        bytes32 txHash =
            safe.getTransactionHash(recipient, 0.1 ether, "", 0, 0, 0, 0, address(0), address(0), safe.nonce());
        // Threshold is 2. Safe checks only the first two signatures, which must be sorted.
        // Put the two independent owners first and append the founder signature afterwards.
        uint256[] memory independent = _signersAAndB();
        bytes memory signatures = _signHash(txHash, independent, false);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(founderPk, txHash);
        signatures = bytes.concat(signatures, r, s, bytes1(v));
        vm.expectRevert(FounderGuard.FounderSignatureRequired.selector);
        safe.execTransaction(recipient, 0.1 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);
    }

    function test_ContractOwnerSignatureAcceptedAlongsideFounder() public {
        AcceptAll1271 contractOwner = new AcceptAll1271();
        // Replace ownerB with the contract owner, signed by founder + ownerA.
        _exec(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature(
                "swapOwner(address,address,address)", _prevOwner(ownerB), ownerB, address(contractOwner)
            ),
            0,
            _signersFounderAndA()
        );

        address payable recipient = payable(makeAddr("recipient"));
        bytes32 txHash =
            safe.getTransactionHash(recipient, 0.15 ether, "", 0, 0, 0, 0, address(0), address(0), safe.nonce());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(founderPk, txHash);
        bytes memory founderSig = abi.encodePacked(r, s, v);

        // Static signatures occupy 2 * 65 = 130 bytes. Dynamic contract signature starts there.
        (bytes memory contractStatic, bytes memory contractDynamic) = _contractSig(address(contractOwner), 130, hex"01");
        bytes memory signatures = founder < address(contractOwner)
            ? bytes.concat(founderSig, contractStatic, contractDynamic)
            : bytes.concat(contractStatic, founderSig, contractDynamic);
        // If the contract owner sorts before the founder, the dynamic offset is still 130 because
        // both static signatures precede the dynamic bytes. The contract signature blob is appended
        // after both 65-byte slots, so offset 130 is correct either way.
        safe.execTransaction(recipient, 0.15 ether, "", 0, 0, 0, 0, address(0), payable(address(0)), signatures);
        assertEq(recipient.balance, 0.15 ether);
    }

    function test_FounderContractSignatureAccepted() public {
        AcceptAll1271 founderContract = new AcceptAll1271();
        FounderGuard contractGuard = new FounderGuard(address(founderContract));

        address[] memory owners = new address[](3);
        owners[0] = address(founderContract);
        owners[1] = ownerA;
        owners[2] = ownerB;
        bytes memory initializer = abi.encodeCall(
            ISafeLike.setup, (owners, 2, address(0), bytes(""), FALLBACK_HANDLER, address(0), 0, payable(address(0)))
        );
        ISafeLike contractSafe = ISafeLike(_create(initializer, 99));
        vm.deal(address(contractSafe), 1 ether);

        _installContractFounderGuard(contractSafe, contractGuard, address(founderContract));

        address payable recipient = payable(makeAddr("contract-founder-recipient"));
        bytes memory data = "";
        bytes32 txHash = contractSafe.getTransactionHash(
            recipient, 0.25 ether, data, 0, 0, 0, 0, address(0), address(0), contractSafe.nonce()
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerAPk, txHash);
        bytes memory ownerSig = abi.encodePacked(r, s, v);
        (bytes memory founderStatic, bytes memory founderDynamic) = _contractSig(address(founderContract), 130, hex"01");
        bytes memory signatures = address(founderContract) < ownerA
            ? bytes.concat(founderStatic, ownerSig, founderDynamic)
            : bytes.concat(ownerSig, founderStatic, founderDynamic);
        contractSafe.execTransaction(
            recipient, 0.25 ether, data, 0, 0, 0, 0, address(0), payable(address(0)), signatures
        );
        assertEq(recipient.balance, 0.25 ether);
        contractGuard.assertSafeConfig(address(contractSafe));
    }

    function test_SetGuardRemovalReverts() public {
        _execExpectRevert(
            safe, address(safe), 0, abi.encodeWithSignature("setGuard(address)", address(0)), 0, _signersFounderAndA()
        );
        assertEq(_guardOf(address(safe)), address(guard));
    }

    function test_SetGuardReplacementReverts() public {
        FounderGuard other = new FounderGuard(founder);
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("setGuard(address)", address(other)),
            0,
            _signersFounderAndA()
        );
        assertEq(_guardOf(address(safe)), address(guard));
    }

    function test_EnableModuleReverts() public {
        DrainModule module = new DrainModule();
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("enableModule(address)", address(module)),
            0,
            _signersFounderAndA()
        );
        assertFalse(safe.isModuleEnabled(address(module)));
    }

    function test_ModuleEnabledBeforeGuardCannotExecuteAfterModuleGuard() public {
        ISafeLike fresh = _deploySafe(SAFE_L2, 7);
        DrainModule module = new DrainModule();
        _exec(
            fresh,
            address(fresh),
            0,
            abi.encodeWithSignature("enableModule(address)", address(module)),
            0,
            _signersFounderAndA()
        );
        assertTrue(fresh.isModuleEnabled(address(module)));

        // Install the module guard before the transaction guard so the leftover module is covered
        // immediately. Owner transactions then stay frozen until that module is disabled.
        _exec(
            fresh,
            address(fresh),
            0,
            abi.encodeWithSignature("setModuleGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        _exec(
            fresh,
            address(fresh),
            0,
            abi.encodeWithSignature("setGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        vm.expectRevert(FounderGuard.ModuleTransactionForbidden.selector);
        module.drain(address(fresh), payable(address(this)));

        address payable recipient = payable(makeAddr("blocked-by-module"));
        _execExpectRevert(fresh, recipient, 0.1 ether, "", 0, _signersFounderAndA());

        _exec(
            fresh,
            address(fresh),
            0,
            abi.encodeWithSignature("disableModule(address,address)", address(1), address(module)),
            0,
            _signersFounderAndA()
        );
        _exec(fresh, recipient, 0.1 ether, "", 0, _signersFounderAndA());
        assertEq(recipient.balance, 0.1 ether);
        guard.assertSafeConfig(address(fresh));
    }

    function test_ModuleGuardRejectsModuleExecution() public {
        vm.prank(address(safe));
        vm.expectRevert(FounderGuard.ModuleTransactionForbidden.selector);
        guard.checkModuleTransaction(address(this), 0, "", 0, address(this));
    }

    function test_DelegatecallToArbitraryTargetReverts() public {
        GuardSlotWiper wiper = new GuardSlotWiper();
        _execExpectRevert(safe, address(wiper), 0, abi.encodeWithSignature("wipe()"), 1, _signersFounderAndA());
        assertEq(_guardOf(address(safe)), address(guard));
    }

    function test_DelegatecallToMultiSendReverts() public {
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", bytes(""));
        _execExpectRevert(safe, MULTI_SEND, 0, data, 1, _signersFounderAndA());
    }

    function test_MultiSendCallOnlyDelegatecallPaymentSucceeds() public {
        address payable recipient = payable(makeAddr("recipient"));
        bytes memory packed = abi.encodePacked(uint8(0), recipient, uint256(0.5 ether), uint256(0));
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", packed);
        _exec(safe, MULTI_SEND_CALL_ONLY, 0, data, 1, _signersFounderAndA());
        assertEq(recipient.balance, 0.5 ether);
    }

    function test_MultiSendCallOnlyCannotRemoveGuard() public {
        bytes memory inner = abi.encodeWithSignature("setGuard(address)", address(0));
        bytes memory packed = abi.encodePacked(uint8(0), address(safe), uint256(0), inner.length, inner);
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", packed);
        _execExpectRevert(safe, MULTI_SEND_CALL_ONLY, 0, data, 1, _signersFounderAndA());
        assertEq(_guardOf(address(safe)), address(guard));
    }

    function test_MultiSendCallOnlyCannotSwapOutFounder() public {
        bytes memory inner =
            abi.encodeWithSignature("swapOwner(address,address,address)", _prevOwner(founder), founder, ownerC);
        bytes memory packed = abi.encodePacked(uint8(0), address(safe), uint256(0), inner.length, inner);
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", packed);
        _execExpectRevert(safe, MULTI_SEND_CALL_ONLY, 0, data, 1, _signersFounderAndA());
        assertTrue(safe.isOwner(founder));
    }

    function test_FallbackHandlerChangeReverts() public {
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("setFallbackHandler(address)", address(0xBEEF)),
            0,
            _signersFounderAndA()
        );
    }

    function test_SwapFounderOutReverts() public {
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("swapOwner(address,address,address)", _prevOwner(founder), founder, ownerC),
            0,
            _signersFounderAndA()
        );
        assertTrue(safe.isOwner(founder));
    }

    function test_RemoveFounderReverts() public {
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("removeOwner(address,address,uint256)", _prevOwner(founder), founder, 2),
            0,
            _signersFounderAndA()
        );
        assertTrue(safe.isOwner(founder));
    }

    function test_SwapIndependentOwnerSucceeds() public {
        _exec(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("swapOwner(address,address,address)", _prevOwner(ownerB), ownerB, ownerC),
            0,
            _signersFounderAndA()
        );
        assertTrue(safe.isOwner(ownerC));
        assertFalse(safe.isOwner(ownerB));
        assertTrue(safe.isOwner(founder));
    }

    function test_ThresholdOneRevertsAndThresholdTwoAndThreeSucceed() public {
        _execExpectRevert(
            safe, address(safe), 0, abi.encodeWithSignature("changeThreshold(uint256)", 1), 0, _signersFounderAndA()
        );
        assertEq(safe.getThreshold(), 2);

        _exec(safe, address(safe), 0, abi.encodeWithSignature("changeThreshold(uint256)", 2), 0, _signersFounderAndA());
        assertEq(safe.getThreshold(), 2);

        _exec(safe, address(safe), 0, abi.encodeWithSignature("changeThreshold(uint256)", 3), 0, _signersFounderAndA());
        assertEq(safe.getThreshold(), 3);

        address payable recipient = payable(makeAddr("threshold-3"));
        _execExpectRevert(safe, recipient, 0.1 ether, "", 0, _signersFounderAndA());
        uint256[] memory three = new uint256[](3);
        three[0] = founderPk;
        three[1] = ownerAPk;
        three[2] = ownerBPk;
        _sortPks(three);
        _exec(safe, recipient, 0.1 ether, "", 0, three);
        assertEq(recipient.balance, 0.1 ether);
        guard.assertSafeConfig(address(safe));
    }

    function test_OwnerCountBoundariesTwoThreeFiveAndSix() public {
        // 3 owners is the setup default and is accepted.
        assertEq(safe.getOwners().length, 3);
        guard.assertSafeConfig(address(safe));

        // 2 owners cannot satisfy the vault policy, even before the guard is installed.
        ISafeLike twoOwnerSafe = _deploySafeWithOwners(_ownersOf(2), 2, 21);
        vm.expectRevert(FounderGuard.InvalidOwnerCount.selector);
        guard.assertSafeConfig(address(twoOwnerSafe));

        // Expand from 3 to 5. The fifth owner is allowed; the sixth is not.
        _exec(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("addOwnerWithThreshold(address,uint256)", ownerC, 2),
            0,
            _signersFounderAndA()
        );
        address ownerD = vm.addr(0xE11E);
        _exec(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("addOwnerWithThreshold(address,uint256)", ownerD, 2),
            0,
            _signersFounderAndA()
        );
        assertEq(safe.getOwners().length, 5);
        guard.assertSafeConfig(address(safe));

        address ownerE = vm.addr(0xF11E);
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("addOwnerWithThreshold(address,uint256)", ownerE, 2),
            0,
            _signersFounderAndA()
        );
        assertEq(safe.getOwners().length, 5);

        address[] memory sixOwners = new address[](6);
        sixOwners[0] = founder;
        sixOwners[1] = ownerA;
        sixOwners[2] = ownerB;
        sixOwners[3] = ownerC;
        sixOwners[4] = vm.addr(0xE11E);
        sixOwners[5] = vm.addr(0xF11E);
        ISafeLike sixOwnerSafe = _deploySafeWithOwners(sixOwners, 2, 26);
        // Both guard installs stay unguarded only when the module guard is set before setGuard.
        // The six-owner setup is otherwise a normal threshold-2 Safe, so founder + ownerA can sign.
        _exec(
            sixOwnerSafe,
            address(sixOwnerSafe),
            0,
            abi.encodeWithSignature("setModuleGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        _exec(
            sixOwnerSafe,
            address(sixOwnerSafe),
            0,
            abi.encodeWithSignature("setGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        vm.expectRevert(FounderGuard.InvalidOwnerCount.selector);
        guard.assertSafeConfig(address(sixOwnerSafe));
        address payable recipient = payable(makeAddr("six-owner"));
        vm.deal(address(sixOwnerSafe), 1 ether);
        _execExpectRevert(sixOwnerSafe, recipient, 0.1 ether, "", 0, _signersFounderAndA());
    }

    function test_RemoveOwnerBelowMinimumReverts() public {
        _execExpectRevert(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("removeOwner(address,address,uint256)", _prevOwner(ownerB), ownerB, 2),
            0,
            _signersFounderAndA()
        );
        assertEq(safe.getOwners().length, 3);
    }

    function test_L1SafeSingletonPaymentAndBypass() public {
        ISafeLike l1 = _deploySafe(SAFE_L1, 3);
        _installGuard(l1);
        assertEq(l1.VERSION(), "1.5.0");
        address payable recipient = payable(makeAddr("l1-recipient"));
        _exec(l1, recipient, 1 ether, "", 0, _signersFounderAndA());
        assertEq(recipient.balance, 1 ether);
        _execExpectRevert(l1, recipient, 1 ether, "", 0, _signersAAndB());
        _execExpectRevert(
            l1, address(l1), 0, abi.encodeWithSignature("setGuard(address)", address(0)), 0, _signersFounderAndA()
        );
    }

    function test_ModuleGuardMustBeInstalledBeforeOtherGuardedTx() public {
        ISafeLike fresh = _deploySafe(SAFE_L2, 11);
        _exec(
            fresh,
            address(fresh),
            0,
            abi.encodeWithSignature("setGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        address payable recipient = payable(makeAddr("early"));
        _execExpectRevert(fresh, recipient, 1 ether, "", 0, _signersFounderAndA());
        _exec(
            fresh,
            address(fresh),
            0,
            abi.encodeWithSignature("setModuleGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        _exec(fresh, recipient, 1 ether, "", 0, _signersFounderAndA());
        assertEq(recipient.balance, 1 ether);
    }

    function _singletonOf(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, bytes32(0)))));
    }

    function _ownersOf(uint256 count) internal view returns (address[] memory owners) {
        owners = new address[](count);
        owners[0] = founder;
        for (uint256 i = 1; i < count; ++i) {
            owners[i] = vm.addr(0x1000 + i);
        }
    }

    function _deploySafeWithOwners(address[] memory owners, uint256 threshold, uint256 salt)
        internal
        returns (ISafeLike deployed)
    {
        bytes memory initializer = abi.encodeCall(
            ISafeLike.setup,
            (owners, threshold, address(0), bytes(""), FALLBACK_HANDLER, address(0), 0, payable(address(0)))
        );
        deployed = ISafeLike(_create(initializer, salt));
    }

    function _sortPks(uint256[] memory pks) internal pure {
        for (uint256 i = 0; i < pks.length; ++i) {
            for (uint256 j = i + 1; j < pks.length; ++j) {
                if (vm.addr(pks[j]) < vm.addr(pks[i])) {
                    (pks[i], pks[j]) = (pks[j], pks[i]);
                }
            }
        }
    }

    function _prevOwner(address owner) internal view returns (address) {
        address[] memory owners = safe.getOwners();
        address prev = address(1);
        for (uint256 i = 0; i < owners.length; ++i) {
            if (owners[i] == owner) return prev;
            prev = owners[i];
        }
        revert("missing owner");
    }

    function _create(bytes memory initializer, uint256 salt) internal returns (address) {
        (bool ok, bytes memory ret) = FACTORY.call(
            abi.encodeWithSignature("createProxyWithNonce(address,bytes,uint256)", SAFE_L2, initializer, salt)
        );
        require(ok, "create");
        return abi.decode(ret, (address));
    }

    function _installContractFounderGuard(ISafeLike contractSafe, FounderGuard contractGuard, address founderContract)
        internal
    {
        _execContractFounder(
            contractSafe, founderContract, abi.encodeWithSignature("setGuard(address)", address(contractGuard))
        );
        _execContractFounder(
            contractSafe, founderContract, abi.encodeWithSignature("setModuleGuard(address)", address(contractGuard))
        );
    }

    function _execContractFounder(ISafeLike contractSafe, address founderContract, bytes memory data) internal {
        bytes32 txHash = contractSafe.getTransactionHash(
            address(contractSafe), 0, data, 0, 0, 0, 0, address(0), address(0), contractSafe.nonce()
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerAPk, txHash);
        bytes memory ownerSig = abi.encodePacked(r, s, v);
        (bytes memory founderStatic, bytes memory founderDynamic) = _contractSig(founderContract, 130, hex"01");
        bytes memory signatures = founderContract < ownerA
            ? bytes.concat(founderStatic, ownerSig, founderDynamic)
            : bytes.concat(ownerSig, founderStatic, founderDynamic);
        contractSafe.execTransaction(
            address(contractSafe), 0, data, 0, 0, 0, 0, address(0), payable(address(0)), signatures
        );
    }
}
