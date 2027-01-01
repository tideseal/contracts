// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {FounderGuard} from "../../../src/safe/FounderGuard.sol";
import {SafeRuntimeBytecode} from "./SafeRuntimeBytecode.sol";

interface ISafeProxyFactory {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce)
        external
        returns (address proxy);
}

interface ISafeLike {
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;

    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool success);

    function getTransactionHash(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address refundReceiver,
        uint256 _nonce
    ) external view returns (bytes32);

    function nonce() external view returns (uint256);
    function getThreshold() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
    function isOwner(address owner) external view returns (bool);
    function approveHash(bytes32 hashToApprove) external;
    function isModuleEnabled(address module) external view returns (bool);
    function getModulesPaginated(address start, uint256 pageSize)
        external
        view
        returns (address[] memory array, address next);
    function VERSION() external view returns (string memory);
    function getStorageAt(uint256 offset, uint256 length) external view returns (bytes memory);
    function checkSignatures(address executor, bytes32 dataHash, bytes memory signatures) external view;
}

interface IERC1271Signer {
    function isValidSignature(bytes32 hash, bytes memory signature) external view returns (bytes4);
}

/// @dev Accepts any signature. Used only to prove the guard treats an EIP-1271 owner as a signer
///      after Safe itself has accepted the contract signature.
contract AcceptAll1271 {
    function isValidSignature(bytes32, bytes memory) external pure returns (bytes4) {
        return 0x1626ba7e;
    }
}

/// @dev Delegatecall target that clears the Safe guard storage slot.
contract GuardSlotWiper {
    bytes32 internal constant GUARD_STORAGE_SLOT = 0x4a204f620c8c5ccdca3fd54d003badd85ba500436a431f0cbda4f558c93c34c8;

    function wipe() external {
        bytes32 slot = GUARD_STORAGE_SLOT;
        assembly ("memory-safe") {
            sstore(slot, 0)
        }
    }
}

/// @dev Module that tries to pull the Safe balance. Module execution must never succeed.
contract DrainModule {
    function drain(address safe, address payable to) external {
        IModuleSafe(safe).execTransactionFromModule(to, safe.balance, "", 0);
    }
}

interface IModuleSafe {
    function execTransactionFromModule(address to, uint256 value, bytes memory data, uint8 operation)
        external
        returns (bool);
}

abstract contract SafeTestLib is Test {
    address internal constant SAFE_L2 = 0xEdd160fEBBD92E350D4D398fb636302fccd67C7e;
    address internal constant SAFE_L1 = 0xFf51A5898e281Db6DfC7855790607438dF2ca44b;
    address internal constant FACTORY = 0x14F2982D601c9458F93bd70B218933A6f8165e7b;
    address internal constant FALLBACK_HANDLER = 0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4;
    address internal constant MULTI_SEND_CALL_ONLY = 0xA83c336B20401Af773B6219BA5027174338D1836;
    address internal constant MULTI_SEND = 0x218543288004CD07832472D464648173c77D7eB7;

    bytes32 internal constant GUARD_SLOT = 0x4a204f620c8c5ccdca3fd54d003badd85ba500436a431f0cbda4f558c93c34c8;
    bytes32 internal constant MODULE_GUARD_SLOT = 0xb104e0b93118902c651344349b610029d694cfdec91c589c91ebafbcd0289947;

    uint256 internal founderPk;
    uint256 internal ownerAPk;
    uint256 internal ownerBPk;
    uint256 internal ownerCPk;
    address internal founder;
    address internal ownerA;
    address internal ownerB;
    address internal ownerC;

    FounderGuard internal guard;

    function _initOwners() internal {
        founderPk = 0xA11CE;
        ownerAPk = 0xB0B;
        ownerBPk = 0xC0FFEE;
        ownerCPk = 0xD00D;
        founder = vm.addr(founderPk);
        ownerA = vm.addr(ownerAPk);
        ownerB = vm.addr(ownerBPk);
        ownerC = vm.addr(ownerCPk);
        guard = new FounderGuard(founder);
    }

    function _etchOfficialSafe() internal {
        vm.etch(SAFE_L2, SafeRuntimeBytecode.SAFE_L2_RUNTIME());
        vm.etch(SAFE_L1, SafeRuntimeBytecode.SAFE_L1_RUNTIME());
        vm.etch(FACTORY, SafeRuntimeBytecode.FACTORY_RUNTIME());
        vm.etch(FALLBACK_HANDLER, SafeRuntimeBytecode.FALLBACK_HANDLER_RUNTIME());
        vm.etch(MULTI_SEND_CALL_ONLY, SafeRuntimeBytecode.MULTI_SEND_CALL_ONLY_RUNTIME());
        vm.etch(MULTI_SEND, SafeRuntimeBytecode.MULTI_SEND_RUNTIME());
    }

    function _defaultOwners() internal view returns (address[] memory owners) {
        owners = new address[](3);
        owners[0] = founder;
        owners[1] = ownerA;
        owners[2] = ownerB;
    }

    function _deploySafe(address singleton, uint256 salt) internal returns (ISafeLike safe) {
        bytes memory initializer = abi.encodeCall(
            ISafeLike.setup,
            (_defaultOwners(), 2, address(0), bytes(""), FALLBACK_HANDLER, address(0), 0, payable(address(0)))
        );
        address proxy = ISafeProxyFactory(FACTORY).createProxyWithNonce(singleton, initializer, salt);
        safe = ISafeLike(proxy);
        vm.deal(proxy, 10 ether);
    }

    function _installGuard(ISafeLike safe) internal {
        // Guard installation is itself unguarded: Safe reads the guard slot before execution.
        _exec(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("setGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        _exec(
            safe,
            address(safe),
            0,
            abi.encodeWithSignature("setModuleGuard(address)", address(guard)),
            0,
            _signersFounderAndA()
        );
        guard.assertSafeConfig(address(safe));
    }

    function _signersFounderAndA() internal view returns (uint256[] memory pks) {
        pks = new uint256[](2);
        if (founder < ownerA) {
            pks[0] = founderPk;
            pks[1] = ownerAPk;
        } else {
            pks[0] = ownerAPk;
            pks[1] = founderPk;
        }
    }

    function _signersAAndB() internal view returns (uint256[] memory pks) {
        pks = new uint256[](2);
        if (ownerA < ownerB) {
            pks[0] = ownerAPk;
            pks[1] = ownerBPk;
        } else {
            pks[0] = ownerBPk;
            pks[1] = ownerAPk;
        }
    }

    function _exec(ISafeLike safe, address to, uint256 value, bytes memory data, uint8 operation, uint256[] memory pks)
        internal
        returns (bool)
    {
        bytes32 txHash =
            safe.getTransactionHash(to, value, data, operation, 0, 0, 0, address(0), address(0), safe.nonce());
        bytes memory signatures = _signHash(txHash, pks, false);
        return safe.execTransaction(to, value, data, operation, 0, 0, 0, address(0), payable(address(0)), signatures);
    }

    function _execExpectRevert(
        ISafeLike safe,
        address to,
        uint256 value,
        bytes memory data,
        uint8 operation,
        uint256[] memory pks
    ) internal {
        bytes32 txHash = safe.getTransactionHash(
            to, value, data, operation, 0, 0, 0, address(0), address(0), safe.nonce()
        );
        bytes memory signatures = _signHash(txHash, pks, false);
        vm.expectRevert();
        safe.execTransaction(to, value, data, operation, 0, 0, 0, address(0), payable(address(0)), signatures);
    }

    function _signHash(bytes32 txHash, uint256[] memory pks, bool ethSign)
        internal
        pure
        returns (bytes memory signatures)
    {
        signatures = "";
        for (uint256 i = 0; i < pks.length; ++i) {
            bytes32 digest = ethSign ? keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", txHash)) : txHash;
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(pks[i], digest);
            if (ethSign) v += 4;
            signatures = bytes.concat(signatures, r, s, bytes1(v));
        }
    }

    function _approvedHashSig(address owner) internal pure returns (bytes memory) {
        return abi.encodePacked(bytes32(uint256(uint160(owner))), bytes32(0), uint8(1));
    }

    function _contractSig(address owner, uint256 dynamicOffset, bytes memory contractSignature)
        internal
        pure
        returns (bytes memory staticPart, bytes memory dynamicPart)
    {
        staticPart = abi.encodePacked(bytes32(uint256(uint160(owner))), bytes32(dynamicOffset), uint8(0));
        dynamicPart = abi.encodePacked(uint256(contractSignature.length), contractSignature);
    }

    function _concatSorted(bytes memory sigX, address addrX, bytes memory sigY, address addrY)
        internal
        pure
        returns (bytes memory)
    {
        return addrX < addrY ? bytes.concat(sigX, sigY) : bytes.concat(sigY, sigX);
    }

    function _multiSendPaymentAndCall(address payable recipient, uint256 amount, address target, bytes memory data)
        internal
        pure
        returns (bytes memory)
    {
        bytes memory payment = abi.encodePacked(uint8(0), recipient, amount, uint256(0));
        bytes memory callTx = abi.encodePacked(uint8(0), target, uint256(0), data.length, data);
        return abi.encodeWithSignature("multiSend(bytes)", bytes.concat(payment, callTx));
    }

    function _guardOf(address safe) internal view returns (address) {
        bytes memory raw = ISafeLike(safe).getStorageAt(uint256(GUARD_SLOT), 1);
        return address(uint160(uint256(bytes32(raw))));
    }
}
