// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { MockPositionManager } from "./mocks/MockPositionManager.sol";
import { MockUniswapV3Pool } from "./mocks/MockUniswapV3Pool.sol";

/// @title AtomicGreenManagerFixed
/// @notice Fixes both independent defects from the Atomic Green incident:
///         1. The manager signature is an EIP-712 digest bound to the position
///            id, caller, recipient, amount, nonce, deadline, chain id, and the
///            verifying contract. Nonces are consumed exactly once.
///         2. The burn is rejected when spot deviates from the TWAP, and the
///            signed amount must equal the position's current ARB composition.
contract AtomicGreenManagerFixed {
    bytes32 public constant BURN_TYPEHASH = keccak256(
        "Burn(uint256 positionId,address caller,address recipient,uint256 amount,uint256 nonce,uint256 deadline)"
    );

    bytes32 public immutable DOMAIN_SEPARATOR;
    address public immutable managerSigner;
    MockPositionManager public immutable positionManager;
    MockUniswapV3Pool public immutable pool;
    uint256 public immutable maxDeviationBps;

    mapping(address => uint256) public nonces;

    event PartialBurn(
        uint256 indexed positionId, address indexed recipient, uint256 amount, uint256 arbOut, uint256 usdcOut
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

        DOMAIN_SEPARATOR = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("AtomicGreen"),
                keccak256("1"),
                block.chainid,
                address(this)
            )
        );
    }

    function hashBurn(
        uint256 positionId,
        address caller,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(BURN_TYPEHASH, positionId, caller, recipient, amount, nonce, deadline)
        );
        return keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR, structHash));
    }

    function partialBurn(
        uint256 positionId,
        uint256 amount,
        address recipient,
        uint256 deadline,
        bytes calldata signature
    ) external {
        // Deadlines are inherently time-based; a small validator drift is acceptable.
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp <= deadline, "Expired");

        uint256 nonce = nonces[msg.sender];
        bytes32 digest = hashBurn(positionId, msg.sender, recipient, amount, nonce, deadline);
        require(_recover(digest, signature) == managerSigner, "BadSignature");

        // Independent defense: never settle at a spot the caller can move.
        _checkPrice();

        // Bind the authorization to the position's current composition.
        // The USDC leg is validated by the position manager's actual burn below.
        // forge-lint: disable-next-line(unused-return)
        (uint256 arbOut,) = positionManager.previewBurn(positionId);
        require(arbOut == amount, "AmountMismatch");

        nonces[msg.sender] = nonce + 1;
        (uint256 actualArb, uint256 actualUsdc) = positionManager.burn(positionId, recipient);
        // The event reports the settled amounts after the burn.
        // forge-lint: disable-next-line(reentrancy-events)
        emit PartialBurn(positionId, recipient, amount, actualArb, actualUsdc);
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

        // Reject malleable signatures: only the canonical low-s form is valid.
        require(v == 27 || v == 28, "BadSignature");
        require(uint256(s) <= 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0, "BadSignature");

        // forge-lint: disable-next-line(ecrecover)
        return ecrecover(digest, v, r, s);
    }
}
