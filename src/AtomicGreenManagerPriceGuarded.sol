// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { MockPositionManager } from "./mocks/MockPositionManager.sol";
import { MockUniswapV3Pool } from "./mocks/MockUniswapV3Pool.sol";

/// @title AtomicGreenManagerPriceGuarded
/// @notice The same unbound manager signature as the vulnerable contract, but
///         the burn is rejected when the pool's spot price deviates from its
///         slow-moving TWAP. This isolates the price-manipulation defense: even
///         a replayable signature cannot be settled at a flash-loan-skewed price.
contract AtomicGreenManagerPriceGuarded {
    address public immutable managerSigner;
    MockPositionManager public immutable positionManager;
    MockUniswapV3Pool public immutable pool;
    uint256 public immutable maxDeviationBps;

    event PartialBurn(
        uint256 indexed positionId, address indexed recipient, uint256 signedAmount, uint256 arbOut, uint256 usdcOut
    );

    constructor(
        address _managerSigner,
        MockPositionManager _positionManager,
        MockUniswapV3Pool _pool,
        uint256 _maxDeviationBps
    ) {
        require(_managerSigner != address(0), "zero signer");
        require(address(_positionManager) != address(0), "zero manager");
        require(address(_pool) != address(0), "zero pool");
        require(_maxDeviationBps <= 10_000, "deviation");
        managerSigner = _managerSigner;
        positionManager = _positionManager;
        pool = _pool;
        maxDeviationBps = _maxDeviationBps;
    }

    function burnDigest(uint256 amount) public pure returns (bytes32) {
        return keccak256(abi.encode(amount));
    }

    function partialBurn(uint256 positionId, uint256 amount, address recipient, bytes calldata signature) external {
        address signer = _recover(burnDigest(amount), signature);
        require(signer == managerSigner, "BadSignature");
        _checkPrice();

        (uint256 arbOut, uint256 usdcOut) = positionManager.burn(positionId, recipient);
        // This variant only isolates the price guard; the signature remains unbound.
        // forge-lint: disable-next-line(reentrancy-events)
        emit PartialBurn(positionId, recipient, amount, arbOut, usdcOut);
    }

    function _checkPrice() internal view {
        uint256 spot = pool.spotPrice();
        uint256 twap = pool.twapPrice();
        uint256 lower = (twap * (10_000 - maxDeviationBps)) / 10_000;
        uint256 upper = (twap * (10_000 + maxDeviationBps)) / 10_000;
        require(spot >= lower && spot <= upper, "PriceDeviation");
    }

    function _recover(bytes32 digest, bytes calldata signature) internal pure returns (address) {
        require(signature.length == 65, "BadSignatureLength");
        bytes32 r = bytes32(signature[0:32]);
        bytes32 s = bytes32(signature[32:64]);
        uint8 v = uint8(signature[64]);
        // Signature binding is out of scope for this variant.
        // forge-lint: disable-next-line(ecrecover)
        return ecrecover(digest, v, r, s);
    }
}
