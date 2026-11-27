// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { MockUniswapV3Pool } from "./MockUniswapV3Pool.sol";

/// @notice Minimal Uniswap V3 position manager. A position is a claim on the
///         pool's ARB/USDC reserves. The token composition is computed from the
///         pool's instantaneous spot price, exactly the behavior that made the
///         Atomic Green burns manipulable.
contract MockPositionManager {
    struct Position {
        address owner;
        uint256 arbAmount; // ARB at the lower bound
        uint256 usdcAmount; // USDC at the upper bound
        uint256 lowerPrice; // USDC per ARB, 1e18
        uint256 upperPrice; // USDC per ARB, 1e18
        bool burned;
    }

    MockUniswapV3Pool public immutable pool;
    uint256 public nextTokenId = 50;
    mapping(uint256 => Position) public positions;

    event PositionMinted(uint256 indexed tokenId, address indexed owner, uint256 arbAmount, uint256 usdcAmount);
    event PositionBurned(uint256 indexed tokenId, address indexed recipient, uint256 arbOut, uint256 usdcOut);

    constructor(MockUniswapV3Pool _pool) {
        require(address(_pool) != address(0), "zero pool");
        pool = _pool;
    }

    function mint(address owner, uint256 arbAmount, uint256 usdcAmount, uint256 lowerPrice, uint256 upperPrice)
        external
        returns (uint256 tokenId)
    {
        require(owner != address(0), "zero owner");
        require(lowerPrice < upperPrice, "range");
        tokenId = nextTokenId++;
        positions[tokenId] = Position(owner, arbAmount, usdcAmount, lowerPrice, upperPrice, false);
        emit PositionMinted(tokenId, owner, arbAmount, usdcAmount);
    }

    function previewBurn(uint256 tokenId) public view returns (uint256 arbOut, uint256 usdcOut) {
        Position storage p = positions[tokenId];
        require(p.owner != address(0), "unknown");
        require(!p.burned, "burned");
        return _composition(p);
    }

    function burn(uint256 tokenId, address recipient) external returns (uint256 arbOut, uint256 usdcOut) {
        Position storage p = positions[tokenId];
        require(p.owner == msg.sender, "not owner");
        require(!p.burned, "burned");

        (arbOut, usdcOut) = _composition(p);
        p.burned = true;
        emit PositionBurned(tokenId, recipient, arbOut, usdcOut);
        pool.burn(arbOut, usdcOut, recipient);
    }

    function _composition(Position storage p) internal view returns (uint256 arbOut, uint256 usdcOut) {
        uint256 price = pool.spotPrice();
        if (price <= p.lowerPrice) {
            return (p.arbAmount, 0);
        }
        if (price >= p.upperPrice) {
            return (0, p.usdcAmount);
        }

        // Linear interpolation between the two bounds. Multiply before dividing
        // to avoid an unnecessary precision loss.
        uint256 range = p.upperPrice - p.lowerPrice;
        arbOut = (p.arbAmount * (p.upperPrice - price)) / range;
        usdcOut = (p.usdcAmount * (price - p.lowerPrice)) / range;
    }
}
