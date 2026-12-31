// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ISwapRouter} from "../../src/interfaces/IPancakeV3.sol";

contract MockSwapRouter {
    IERC20 public immutable wbnb;
    IERC20 public immutable tsea;

    /// @notice WBNB wei per whole TSEA, in wei (e.g. 1 TSEA = 1e-6 WBNB -> 1e12).
    uint256 public priceWad;
    bool public revertSwap;

    /// @notice Optional delivery delta (wei TSEA) added to amountOut to exercise OutputMismatch.
    int256 public outputDelta;

    uint256 public swapCalls;
    uint256 public lastAmountOut;
    uint256 public lastAmountInMaximum;
    uint256 public lastAmountIn;

    address public callbackTarget;
    bytes public callbackData;
    bool public callbackArmed;
    bool public callbackAttempted;
    bool public callbackSucceeded;
    bytes4 public callbackRevertSelector;

    constructor(address wbnb_, address tsea_) {
        wbnb = IERC20(wbnb_);
        tsea = IERC20(tsea_);
    }

    function setPriceWad(uint256 p) external {
        priceWad = p;
    }

    function setRevert(bool b) external {
        revertSwap = b;
    }

    function setOutputDelta(int256 d) external {
        outputDelta = d;
    }

    /// @dev Arms a one-shot callback executed after tokens move (models a malicious router/pool
    ///      callback trying to re-enter BurnEngine.settleEpoch while the lock is held).
    function setCallback(address target, bytes calldata data) external {
        callbackTarget = target;
        callbackData = data;
        callbackArmed = true;
        callbackAttempted = false;
        callbackSucceeded = false;
        callbackRevertSelector = bytes4(0);
    }

    function exactOutputSingle(ISwapRouter.ExactOutputSingleParams calldata p)
        external
        payable
        returns (uint256 amountIn)
    {
        require(!revertSwap, "SWAP_REVERT");
        swapCalls += 1;
        amountIn = Math.mulDiv(p.amountOut, priceWad, 1e18);
        require(amountIn <= p.amountInMaximum, "TOO_MUCH_IN");
        require(wbnb.transferFrom(msg.sender, address(this), amountIn), "WF");
        uint256 delivered = uint256(int256(p.amountOut) + outputDelta);
        require(tsea.transfer(p.recipient, delivered), "TF");
        lastAmountOut = p.amountOut;
        lastAmountInMaximum = p.amountInMaximum;
        lastAmountIn = amountIn;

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
