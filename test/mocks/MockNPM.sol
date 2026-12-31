// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {INonfungiblePositionManager} from "../../src/interfaces/IPancakeV3.sol";

contract MockNPM {
    /// @notice Sentinel owner: ownerOf() returns msg.sender (used to test constructors that check
    ///         that the freshly deployed contract owns the position).
    address public constant AUTO_OWNER = address(0xA070000000000000000000000000000000000000);

    struct Pos {
        address owner;
        address token0;
        address token1;
        uint24 fee;
    }

    mapping(uint256 => Pos) internal _pos;
    mapping(uint256 => uint256) public owed0;
    mapping(uint256 => uint256) public owed1;

    uint256 public collectCalls;
    uint256 public lastTokenId;
    address public lastRecipient;
    uint256 public lastAmount0Max;
    uint256 public lastAmount1Max;

    address public callbackTarget;
    bytes public callbackData;
    bool public callbackArmed;
    bool public callbackAttempted;
    bool public callbackSucceeded;
    bytes4 public callbackRevertSelector;

    function setPosition(uint256 id, address owner_, address t0, address t1, uint24 fee_) external {
        _pos[id] = Pos(owner_, t0, t1, fee_);
    }

    /// @dev Arms a one-shot callback executed at the end of `collect` (e.g. simulate a malicious
    ///      NPM/token callback that tries to re-enter FeeVault.collect). Outcome is recorded, not bubbled.
    function setCollectCallback(address target, bytes calldata data) external {
        callbackTarget = target;
        callbackData = data;
        callbackArmed = true;
        callbackAttempted = false;
        callbackSucceeded = false;
        callbackRevertSelector = bytes4(0);
    }

    function setOwed(uint256 id, uint256 a0, uint256 a1) external {
        owed0[id] = a0;
        owed1[id] = a1;
    }

    function ownerOf(uint256 id) external view returns (address) {
        address o = _pos[id].owner;
        return o == AUTO_OWNER ? msg.sender : o;
    }

    function positions(uint256 id)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        Pos memory p = _pos[id];
        return (0, address(0), p.token0, p.token1, p.fee, 0, 0, 0, 0, 0, 0, 0);
    }

    function collect(INonfungiblePositionManager.CollectParams calldata params)
        external
        payable
        returns (uint256 amount0, uint256 amount1)
    {
        Pos memory p = _pos[params.tokenId];
        require(p.owner == AUTO_OWNER || msg.sender == p.owner, "NOT_OWNER");

        collectCalls += 1;
        lastTokenId = params.tokenId;
        lastRecipient = params.recipient;
        lastAmount0Max = params.amount0Max;
        lastAmount1Max = params.amount1Max;

        uint256 a0 = owed0[params.tokenId];
        uint256 a1 = owed1[params.tokenId];
        amount0 = a0 > params.amount0Max ? params.amount0Max : a0;
        amount1 = a1 > params.amount1Max ? params.amount1Max : a1;

        owed0[params.tokenId] = a0 - amount0;
        owed1[params.tokenId] = a1 - amount1;

        if (amount0 > 0) require(IERC20(p.token0).transfer(params.recipient, amount0), "T0");
        if (amount1 > 0) require(IERC20(p.token1).transfer(params.recipient, amount1), "T1");

        if (callbackArmed) {
            callbackArmed = false;
            callbackAttempted = true;
            (bool ok, bytes memory ret) = callbackTarget.call(callbackData);
            callbackSucceeded = ok;
            if (!ok && ret.length >= 4) {
                bytes4 sel;
                assembly {
                    sel := mload(add(ret, 32))
                }
                callbackRevertSelector = sel;
            }
        }
    }
}
