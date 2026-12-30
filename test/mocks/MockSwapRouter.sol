// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ISwapRouter} from "../../src/interfaces/IPancakeV3.sol";

contract MockSwapRouter {
    IERC20 public immutable wbnb;
    IERC20 public immutable tsea;

    /// @notice WBNB wei per TSEA wei, scaled by 1e18 (e.g. 1 TSEA = 1e-6 WBNB -> 1e12).
    uint256 public priceWad;
    bool public revertSwap;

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

    function exactOutputSingle(ISwapRouter.ExactOutputSingleParams calldata p)
        external
        payable
        returns (uint256 amountIn)
    {
        require(!revertSwap, "SWAP_REVERT");
        amountIn = Math.mulDiv(p.amountOut, priceWad, 1e18);
        require(amountIn <= p.amountInMaximum, "TOO_MUCH_IN");
        require(wbnb.transferFrom(msg.sender, address(this), amountIn), "WF");
        require(tsea.transfer(p.recipient, p.amountOut), "TF");
    }
}
