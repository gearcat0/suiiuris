// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

/// @notice Decides whether an address may join, and names the passport behind it.
interface IEligibilityVerifier {
    /// @return nullifier one value per passport, so one passport is one member. Reverts if not eligible.
    function check(address member, bytes calldata proof) external view returns (bytes32 nullifier);
}

/// @notice The verifier the assembly can write committee admissions to.
interface IAdmissions {
    function approve(address member, bytes32 nullifier, bytes32 passportProofLetter) external;
}

interface IAaveV3Pool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);
}

interface ITimelock {
    function cancel(bytes32 id) external;
}
