// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

interface IAtomicGreenManager {
    function partialBurn(uint256 positionId, uint256 amount, address recipient, bytes calldata signature) external;
}
