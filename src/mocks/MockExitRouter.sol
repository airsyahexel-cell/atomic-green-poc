// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { MockERC20 } from "./MockERC20.sol";

/// @notice Fixed-price ARB -> USDC exit route. It stands in for the real
///         ARB/WETH -> WETH/USDC route so the local model can realize the
///         attacker's surplus without using the manipulated pool.
contract MockExitRouter {
    MockERC20 public immutable arb;
    MockERC20 public immutable usdc;
    uint256 public immutable price; // USDC per ARB, 1e18

    constructor(MockERC20 _arb, MockERC20 _usdc, uint256 _price) {
        require(address(_arb) != address(0) && address(_usdc) != address(0), "zero token");
        arb = _arb;
        usdc = _usdc;
        price = _price;
    }

    function swapArbForUsdc(uint256 amountIn, uint256 minOut, address recipient) external returns (uint256 amountOut) {
        require(arb.transferFrom(msg.sender, address(this), amountIn), "transferFrom failed");
        // amountIn is 18-decimal ARB, price is 1e18-scaled USDC per ARB, and
        // amountOut is 6-decimal USDC: divide by 1e30.
        amountOut = (amountIn * price) / 1e30;
        require(amountOut >= minOut, "slippage");
        require(usdc.transfer(recipient, amountOut), "transfer failed");
    }
}
