// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @title FounderGuard
/// @notice Safe transaction guard and module guard for the TIDESEAL OpsVault, BountyVault,
///         and CommunityVault. NOT AUDITED. This contract is outside the frozen core-protocol
///         audit candidate and must not be described as audited.
/// @dev Target Safe release: Safe smart account 1.5.0. On BNB Chain, Safe{Wallet} and the
///      Safe protocol kit deploy the SafeL2 singleton by default
///      (`0xEdd160fEBBD92E350D4D398fb636302fccd67C7e`). The L1 Safe singleton
///      (`0xFf51A5898e281Db6DfC7855790607438dF2ca44b`) uses the same guard interface.
///
///      Policy enforced on every `execTransaction`:
///      - the immutable founder address must be one of the `threshold` signatures Safe checks;
///      - delegatecall is allowed only to the canonical Safe 1.5.0 MultiSendCallOnly;
///      - after execution the Safe must still satisfy the vault configuration invariants.
///
///      There is no owner, admin, upgrade path, or recovery timelock. The founder address is
///      set in the constructor and cannot change. Losing the founder key freezes every Safe
///      that uses this guard.
///
///      Off-chain policies E2 and E4 are intentionally not enforced here.
contract FounderGuard {
    /// @notice Safe 1.5.0 transaction-guard interface id (`ITransactionGuard`).
    bytes4 public constant TRANSACTION_GUARD_INTERFACE_ID = 0xe6d7a83a;
    /// @notice Safe 1.5.0 module-guard interface id (`IModuleGuard`).
    bytes4 public constant MODULE_GUARD_INTERFACE_ID = 0x58401ed8;
    /// @notice ERC-165 interface id.
    bytes4 public constant ERC165_INTERFACE_ID = 0x01ffc9a7;

    /// @notice Minimum Safe threshold. Higher thresholds are allowed up to the owner count.
    uint256 public constant MIN_THRESHOLD = 2;
    /// @notice Minimum owners: founder plus two independent owners.
    uint256 public constant MIN_OWNERS = 3;
    /// @notice Maximum owners: founder plus up to four independent owners.
    uint256 public constant MAX_OWNERS = 5;

    /// @notice Canonical Safe 1.5.0 MultiSendCallOnly. The only delegatecall target allowed.
    /// @dev Safe{Wallet} batches via delegatecall to this library. The library itself rejects nested
    ///      delegatecalls. Arbitrary delegatecall is rejected because it can rewrite Safe storage,
    ///      including the guard slot. Canonical MultiSend (`0x218543288004CD07832472D464648173c77D7eB7`)
    ///      is not allowed.
    address public constant CANONICAL_MULTI_SEND_CALL_ONLY = 0xA83c336B20401Af773B6219BA5027174338D1836;

    /// @notice Canonical Safe 1.5.0 CompatibilityFallbackHandler.
    /// @dev Same address on BNB Chain. Safe 1.5.0 fallback uses CALL, but an arbitrary handler
    ///      is still locked out so token callbacks and ERC-1271 stay on the official handler.
    address public constant CANONICAL_FALLBACK_HANDLER = 0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4;

    /// @dev keccak256("guard_manager.guard.address")
    bytes32 internal constant GUARD_STORAGE_SLOT = 0x4a204f620c8c5ccdca3fd54d003badd85ba500436a431f0cbda4f558c93c34c8;
    /// @dev keccak256("module_manager.module_guard.address")
    bytes32 internal constant MODULE_GUARD_STORAGE_SLOT =
        0xb104e0b93118902c651344349b610029d694cfdec91c589c91ebafbcd0289947;
    /// @dev keccak256("fallback_manager.handler.address")
    bytes32 internal constant FALLBACK_HANDLER_STORAGE_SLOT =
        0x6c9a6c4a39284e37ed1cf53d337577d14212a4870fb976a4366c693b939918d5;

    address internal constant SENTINEL_MODULES = address(0x1);

    bytes4 internal constant SELECTOR_SET_GUARD = 0xe19a9dd9;
    bytes4 internal constant SELECTOR_SET_MODULE_GUARD = 0xe068df37;
    bytes4 internal constant SELECTOR_ENABLE_MODULE = 0x610b5925;
    bytes4 internal constant SELECTOR_SET_FALLBACK_HANDLER = 0xf08a0323;
    bytes4 internal constant SELECTOR_SWAP_OWNER = 0xe318b52b;
    bytes4 internal constant SELECTOR_REMOVE_OWNER = 0xf8dc5dd9;
    bytes4 internal constant SELECTOR_ADD_OWNER = 0x0d582f13;
    bytes4 internal constant SELECTOR_CHANGE_THRESHOLD = 0x694e80c3;

    /// @notice Founder address whose signature is required on every Safe transaction.
    address public immutable founder;

    error ZeroFounder();
    error NotSafe();
    error DelegateCallForbidden();
    error FounderNotOwner();
    error FounderSignatureRequired();
    error InvalidThreshold();
    error InvalidOwnerCount();
    error GuardChangeForbidden();
    error ModuleGuardChangeForbidden();
    error ModuleEnableForbidden();
    error FallbackHandlerChangeForbidden();
    error FounderRemovalForbidden();
    error ThresholdChangeForbidden();
    error OwnerCountChangeForbidden();
    error GuardNotSet();
    error ModuleGuardNotSet();
    error ModulesEnabled();
    error UnexpectedFallbackHandler();
    error ModuleTransactionForbidden();
    error MalformedSignatures();

    /// @param founder_ Founder signer. Immutable. Must be an owner of every Safe that uses this guard.
    constructor(address founder_) {
        if (founder_ == address(0)) revert ZeroFounder();
        founder = founder_;
    }

    /// @notice ERC-165 support required by Safe `setGuard` and `setModuleGuard`.
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == ERC165_INTERFACE_ID || interfaceId == TRANSACTION_GUARD_INTERFACE_ID
            || interfaceId == MODULE_GUARD_INTERFACE_ID;
    }

    /// @notice Safe 1.5.0 calls this after signature verification and before execution.
    /// @dev `msg.sender` is the Safe. The founder must appear in the first `threshold`
    ///      signatures. Extra signatures past the threshold are ignored, matching Safe.
    ///      Signature types:
    ///      - ECDSA (`v` = 27 or 28): founder if `ecrecover` returns the founder.
    ///      - `eth_sign` (`v` > 30): founder if prefixed `ecrecover` returns the founder.
    ///      - approved hash (`v` = 1): founder if `r` encodes the founder. Safe accepts this
    ///        when the founder previously called `approveHash`, or when the founder is
    ///        `msg.sender` of `execTransaction`.
    ///      - contract signature / EIP-1271 (`v` = 0): founder if `r` encodes the founder.
    ///        Safe has already required `isValidSignature` to return the ERC-1271 magic value.
    ///        This guard does not call the founder contract again.
    function checkTransaction(
        address to,
        uint256 value,
        bytes memory data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures,
        address
    ) external view {
        address safe = msg.sender;
        _requireSafeShape(safe);

        // operation 0 = CALL. operation 1 = DELEGATECALL, allowed only for MultiSendCallOnly.
        if (operation == 1) {
            if (to != CANONICAL_MULTI_SEND_CALL_ONLY) revert DelegateCallForbidden();
        } else if (operation != 0) {
            revert DelegateCallForbidden();
        }
        if (!ISafeGuardTarget(safe).isOwner(founder)) revert FounderNotOwner();

        if (to == safe) {
            _rejectForbiddenSelfCall(safe, data);
        }

        uint256 threshold = ISafeGuardTarget(safe).getThreshold();
        if (!_founderSigned(
                safe,
                to,
                value,
                data,
                operation,
                safeTxGas,
                baseGas,
                gasPrice,
                gasToken,
                refundReceiver,
                signatures,
                threshold
            )) {
            revert FounderSignatureRequired();
        }
    }

    /// @notice Safe 1.5.0 calls this after execution, including when the inner call failed
    ///         but the outer transaction did not revert.
    /// @dev Catches configuration changes hidden inside `MultiSendCallOnly` batches, which the
    ///      pre-check cannot see because the outer `to` is the MultiSend library.
    function checkAfterExecution(bytes32, bool) external view {
        _requireSafeShape(msg.sender);
        _requireGuardSlots(msg.sender);
    }

    /// @notice Module transactions carry no owner signatures, so every module execution is rejected.
    /// @dev Safe 1.5.0 module guard. Install this same contract with `setModuleGuard`.
    ///      `enableModule` is also rejected, so a correctly configured vault never reaches this path.
    function checkModuleTransaction(address, uint256, bytes memory, uint8, address) external pure returns (bytes32) {
        revert ModuleTransactionForbidden();
    }

    /// @notice Paired with `checkModuleTransaction`. Unreachable while module execution reverts.
    function checkAfterModuleExecution(bytes32, bool) external pure {}

    /// @notice Reverts unless `safe` currently satisfies the vault configuration invariants.
    /// @dev Useful after guard installation. Does not check historical signatures.
    function assertSafeConfig(address safe) external view {
        _requireSafeShape(safe);
        _requireGuardSlots(safe);
    }

    function _requireSafeShape(address safe) internal view {
        if (safe.code.length == 0) revert NotSafe();
        uint256 threshold = ISafeGuardTarget(safe).getThreshold();
        uint256 ownerCount = ISafeGuardTarget(safe).getOwners().length;
        if (threshold < MIN_THRESHOLD || threshold > ownerCount) revert InvalidThreshold();
        if (ownerCount < MIN_OWNERS || ownerCount > MAX_OWNERS) revert InvalidOwnerCount();
        if (!ISafeGuardTarget(safe).isOwner(founder)) revert FounderNotOwner();
    }

    function _requireGuardSlots(address safe) internal view {
        if (_storageAddress(safe, GUARD_STORAGE_SLOT) != address(this)) revert GuardNotSet();
        if (_storageAddress(safe, MODULE_GUARD_STORAGE_SLOT) != address(this)) revert ModuleGuardNotSet();
        if (_storageAddress(safe, FALLBACK_HANDLER_STORAGE_SLOT) != CANONICAL_FALLBACK_HANDLER) {
            revert UnexpectedFallbackHandler();
        }
        (address[] memory modules, address next) = ISafeGuardTarget(safe).getModulesPaginated(SENTINEL_MODULES, 1);
        if (modules.length != 0 || (next != SENTINEL_MODULES && next != address(0))) revert ModulesEnabled();
    }

    function _rejectForbiddenSelfCall(address safe, bytes memory data) internal view {
        if (data.length < 4) return;
        bytes4 selector = bytes4(data);
        if (selector == SELECTOR_SET_GUARD) revert GuardChangeForbidden();
        if (selector == SELECTOR_SET_MODULE_GUARD) {
            // One-time installation is allowed only when the transaction guard is already active
            // and the module guard is not this contract yet. Any later change, including removal,
            // is rejected. The preferred setup installs both guards before the first guarded tx.
            if (data.length < 36) revert ModuleGuardChangeForbidden();
            address newModuleGuard = abi.decode(_slice(data, 4), (address));
            if (newModuleGuard != address(this) || _storageAddress(safe, MODULE_GUARD_STORAGE_SLOT) == address(this)) {
                revert ModuleGuardChangeForbidden();
            }
        }
        if (selector == SELECTOR_ENABLE_MODULE) revert ModuleEnableForbidden();
        if (selector == SELECTOR_SET_FALLBACK_HANDLER) revert FallbackHandlerChangeForbidden();
        if (selector == SELECTOR_CHANGE_THRESHOLD) {
            if (data.length < 36) revert ThresholdChangeForbidden();
            uint256 newThreshold = abi.decode(_slice(data, 4), (uint256));
            if (newThreshold < MIN_THRESHOLD) revert ThresholdChangeForbidden();
        }
        if (selector == SELECTOR_SWAP_OWNER) {
            if (data.length < 100) revert FounderRemovalForbidden();
            (, address oldOwner,) = abi.decode(_slice(data, 4), (address, address, address));
            if (oldOwner == founder) revert FounderRemovalForbidden();
        }
        if (selector == SELECTOR_REMOVE_OWNER) {
            if (data.length < 100) revert FounderRemovalForbidden();
            (, address owner, uint256 newThreshold) = abi.decode(_slice(data, 4), (address, address, uint256));
            if (owner == founder) revert FounderRemovalForbidden();
            if (newThreshold < MIN_THRESHOLD) revert ThresholdChangeForbidden();
            if (ISafeGuardTarget(safe).getOwners().length - 1 < MIN_OWNERS) revert OwnerCountChangeForbidden();
        }
        if (selector == SELECTOR_ADD_OWNER) {
            if (data.length < 68) revert OwnerCountChangeForbidden();
            (, uint256 newThreshold) = abi.decode(_slice(data, 4), (address, uint256));
            if (newThreshold < MIN_THRESHOLD) revert ThresholdChangeForbidden();
            if (ISafeGuardTarget(safe).getOwners().length + 1 > MAX_OWNERS) revert OwnerCountChangeForbidden();
        }
    }

    function _founderSigned(
        address safe,
        address to,
        uint256 value,
        bytes memory data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures,
        uint256 threshold
    ) internal view returns (bool) {
        if (threshold == 0 || signatures.length < threshold * 65) revert MalformedSignatures();

        // execTransaction increments nonce before the guard hook, so the signed nonce is nonce - 1.
        uint256 signedNonce = ISafeGuardTarget(safe).nonce() - 1;
        bytes32 txHash = ISafeGuardTarget(safe)
            .getTransactionHash(
                to, value, data, operation, safeTxGas, baseGas, gasPrice, gasToken, refundReceiver, signedNonce
            );

        for (uint256 i = 0; i < threshold; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = _signatureSplit(signatures, i);
            if (_recoveredSigner(txHash, v, r, s) == founder) return true;
        }
        return false;
    }

    function _recoveredSigner(bytes32 txHash, uint8 v, bytes32 r, bytes32 s) internal pure returns (address) {
        if (v == 0 || v == 1) {
            // Contract signature or approved hash: owner address is encoded in r.
            return address(uint160(uint256(r)));
        }
        if (v > 30) {
            bytes32 ethSignHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", txHash));
            return ecrecover(ethSignHash, v - 4, r, s);
        }
        return ecrecover(txHash, v, r, s);
    }

    function _signatureSplit(bytes memory signatures, uint256 pos)
        internal
        pure
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        // Same layout Safe uses: {bytes32 r}{bytes32 s}{uint8 v} packed, 65 bytes each.
        assembly ("memory-safe") {
            let signaturePos := mul(0x41, pos)
            r := mload(add(signatures, add(signaturePos, 0x20)))
            s := mload(add(signatures, add(signaturePos, 0x40)))
            v := byte(0, mload(add(signatures, add(signaturePos, 0x60))))
        }
    }

    function _storageAddress(address safe, bytes32 slot) internal view returns (address) {
        bytes memory raw = ISafeGuardTarget(safe).getStorageAt(uint256(slot), 1);
        if (raw.length < 32) revert NotSafe();
        bytes32 word;
        assembly ("memory-safe") {
            word := mload(add(raw, 0x20))
        }
        return address(uint160(uint256(word)));
    }

    function _slice(bytes memory data, uint256 start) internal pure returns (bytes memory out) {
        out = new bytes(data.length - start);
        for (uint256 i = 0; i < out.length; ++i) {
            out[i] = data[i + start];
        }
    }
}

/// @dev Minimal Safe 1.5.0 surface used by the guard. Not a full Safe interface.
interface ISafeGuardTarget {
    function getThreshold() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
    function isOwner(address owner) external view returns (bool);
    function nonce() external view returns (uint256);
    function getModulesPaginated(address start, uint256 pageSize)
        external
        view
        returns (address[] memory array, address next);
    function getStorageAt(uint256 offset, uint256 length) external view returns (bytes memory);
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
}
