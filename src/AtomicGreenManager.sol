// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { MockPositionManager } from "./mocks/MockPositionManager.sol";

/// @title AtomicGreenManager (vulnerable reconstruction)
/// @notice The manager authorises a Uniswap V3 LP burn with a manager signature.
///         The signed digest covers only the requested amount. It does not bind
///         the position id, caller, recipient, nonce, deadline, chain id, or the
///         verifying contract, so one signature can be replayed across every
///         position the manager owns.
/// @dev The on-chain Atomic Green implementation is unverified. This contract is
///      an editorial reconstruction of the documented behaviour, not a bytecode
///      reproduction. See README.md and NOTICE.md.
contract AtomicGreenManager {
    address public immutable managerSigner;
    MockPositionManager public immutable positionManager;

    event PartialBurn(
        uint256 indexed positionId, address indexed recipient, uint256 signedAmount, uint256 arbOut, uint256 usdcOut
    );

    constructor(address _managerSigner, MockPositionManager _positionManager) {
        require(_managerSigner != address(0), "zero signer");
        require(address(_positionManager) != address(0), "zero manager");
        managerSigner = _managerSigner;
        positionManager = _positionManager;
    }

    /// @notice Digest signed by the manager.
    /// @dev Deliberately incomplete: only the amount is covered.
    function burnDigest(uint256 amount) public pure returns (bytes32) {
        return keccak256(abi.encode(amount));
    }

    /// @notice Burn an LP position after checking the manager signature.
    /// @dev The signed `amount` is never compared with the position's actual
    ///      composition. The burn is priced from the pool's current spot.
    function partialBurn(uint256 positionId, uint256 amount, address recipient, bytes calldata signature) external {
        address signer = _recover(burnDigest(amount), signature);
        require(signer == managerSigner, "BadSignature");

        (uint256 arbOut, uint256 usdcOut) = positionManager.burn(positionId, recipient);
        // The vulnerable reconstruction intentionally emits after the external call.
        // forge-lint: disable-next-line(reentrancy-events)
        emit PartialBurn(positionId, recipient, amount, arbOut, usdcOut);
    }

    function _recover(bytes32 digest, bytes calldata signature) internal pure returns (address) {
        require(signature.length == 65, "BadSignatureLength");
        bytes32 r = bytes32(signature[0:32]);
        bytes32 s = bytes32(signature[32:64]);
        uint8 v = uint8(signature[64]);
        // Intentionally left malleable to match the vulnerable reconstruction.
        // forge-lint: disable-next-line(ecrecover)
        return ecrecover(digest, v, r, s);
    }
}
