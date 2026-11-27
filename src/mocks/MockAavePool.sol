// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { MockERC20 } from "./MockERC20.sol";

interface IFlashLoanReceiver {
    function executeOperation(address asset, uint256 amount, uint256 premium, address initiator, bytes calldata params)
        external
        returns (bool);
}

/// @notice Minimal Aave V3-style flash lender with a 0.05% premium.
contract MockAavePool {
    uint256 public constant PREMIUM_BPS = 5; // 0.05%

    event FlashLoan(address indexed receiver, address indexed asset, uint256 amount, uint256 premium);

    function flashLoan(address receiver, address asset, uint256 amount, bytes calldata params) external {
        require(receiver != address(0) && asset != address(0), "zero address");

        uint256 premium = (amount * PREMIUM_BPS) / 10_000;
        uint256 balanceBefore = MockERC20(asset).balanceOf(address(this));
        require(balanceBefore >= amount, "insufficient liquidity");

        require(MockERC20(asset).transfer(receiver, amount), "transfer failed");
        require(
            IFlashLoanReceiver(receiver).executeOperation(asset, amount, premium, msg.sender, params),
            "operation failed"
        );

        uint256 balanceAfter = MockERC20(asset).balanceOf(address(this));
        require(balanceAfter >= balanceBefore + premium, "not repaid");

        // The mock emits after settlement; a production lender should also use a
        // reentrancy guard around the callback.
        // forge-lint: disable-next-line(reentrancy-events)
        emit FlashLoan(receiver, asset, amount, premium);
    }
}
