// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { MockERC20 } from "./MockERC20.sol";

/// @notice Minimal constant-product ARB/USDC pool with a manipulable spot price
///         and a slow-moving TWAP. It is not a full Uniswap V3 implementation:
///         it models the two properties that matter for the Atomic Green case:
///         (1) a swap changes the instantaneous price in the same transaction,
///         and (2) a burn returns the position's current token composition.
contract MockUniswapV3Pool {
    MockERC20 public immutable arb;
    MockERC20 public immutable usdc;
    address public positionManager;

    uint256 public reserveArb;
    uint256 public reserveUsdc;
    uint256 public twapPrice; // USDC per ARB, 1e18
    uint256 public lastTwapUpdate;
    uint256 public constant TWAP_PERIOD = 10 minutes;
    uint256 public constant FEE_BPS = 30; // 0.30%

    event Swap(address indexed sender, uint256 amountIn, uint256 amountOut, uint256 newPrice);
    event Burn(address indexed recipient, uint256 arbOut, uint256 usdcOut, uint256 newPrice);

    constructor(MockERC20 _arb, MockERC20 _usdc, uint256 _arbReserve, uint256 _usdcReserve) {
        require(address(_arb) != address(0) && address(_usdc) != address(0), "zero token");
        arb = _arb;
        usdc = _usdc;
        reserveArb = _arbReserve;
        reserveUsdc = _usdcReserve;
        twapPrice = _spotPrice();
        lastTwapUpdate = block.timestamp;
    }

    function setPositionManager(address _positionManager) external {
        require(_positionManager != address(0), "zero address");
        require(positionManager == address(0), "already set");
        positionManager = _positionManager;
    }

    function spotPrice() public view returns (uint256) {
        return _spotPrice();
    }

    /// @notice Update the TWAP only after a full period. A same-block manipulation
    ///         therefore cannot move the reference price.
    function updateTwap() external {
        // TWAP updates are inherently time-based; this mock has no validator model.
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp >= lastTwapUpdate + TWAP_PERIOD) {
            twapPrice = _spotPrice();
            lastTwapUpdate = block.timestamp;
        }
    }

    function swapArbForUsdc(uint256 amountIn, uint256 minOut, address recipient) external returns (uint256 amountOut) {
        require(amountIn > 0, "zero");
        require(arb.transferFrom(msg.sender, address(this), amountIn), "transferFrom failed");

        uint256 amountInWithFee = amountIn * (10_000 - FEE_BPS);
        amountOut = (reserveUsdc * amountInWithFee) / (reserveArb * 10_000 + amountInWithFee);
        require(amountOut >= minOut, "slippage");

        reserveArb += amountIn;
        reserveUsdc -= amountOut;
        // The event is emitted before the USDC payout; the earlier transferFrom
        // is the only external call in this path.
        // forge-lint: disable-next-line(reentrancy-events)
        emit Swap(msg.sender, amountIn, amountOut, _spotPrice());
        require(usdc.transfer(recipient, amountOut), "transfer failed");
    }

    function burn(uint256 arbAmount, uint256 usdcAmount, address recipient) external {
        require(msg.sender == positionManager, "only position manager");
        require(arbAmount <= reserveArb, "arb reserve");
        require(usdcAmount <= reserveUsdc, "usdc reserve");

        reserveArb -= arbAmount;
        reserveUsdc -= usdcAmount;
        emit Burn(recipient, arbAmount, usdcAmount, _spotPrice());
        if (arbAmount > 0) require(arb.transfer(recipient, arbAmount), "transfer failed");
        if (usdcAmount > 0) require(usdc.transfer(recipient, usdcAmount), "transfer failed");
    }

    function _spotPrice() internal view returns (uint256) {
        if (reserveArb == 0) return 0;
        // reserveUsdc has 6 decimals and reserveArb has 18. Convert the raw
        // ratio into a 1e18-scaled USDC-per-ARB price.
        return (reserveUsdc * 1e30) / reserveArb;
    }
}
