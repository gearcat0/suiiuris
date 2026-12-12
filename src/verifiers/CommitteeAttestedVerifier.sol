// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {IEligibilityVerifier, IAdmissions} from "../interfaces/IExternal.sol";

/// @title CommitteeAttestedVerifier
/// @notice First eligibility verifier. The committee checks an applicant's Souspli `passport-proof`
///         letter (zkPassport proofs of age and nationality, bound to the applicant's address) off
///         chain, and the assembly records the result here: the applicant's address and the
///         passport's nullifier for the society's scope.
/// @dev    An on-chain zero-knowledge verifier can take this contract's place behind
///         IEligibilityVerifier without any change to the society.
contract CommitteeAttestedVerifier is IEligibilityVerifier, IAdmissions {
    address public immutable assemblyAddr;

    mapping(address => bytes32) public nullifierOf;
    mapping(address => bytes32) public proofLetterOf;

    event Approved(address indexed member, bytes32 indexed nullifier, bytes32 passportProofLetter);

    error NotAssembly();
    error NotApproved();

    constructor(address assemblyAddress) {
        assemblyAddr = assemblyAddress;
    }

    /// @inheritdoc IAdmissions
    function approve(address member, bytes32 nullifier, bytes32 passportProofLetter) external {
        if (msg.sender != assemblyAddr) revert NotAssembly();
        nullifierOf[member] = nullifier;
        proofLetterOf[member] = passportProofLetter;
        emit Approved(member, nullifier, passportProofLetter);
    }

    /// @inheritdoc IEligibilityVerifier
    function check(address member, bytes calldata) external view returns (bytes32 nullifier) {
        nullifier = nullifierOf[member];
        if (nullifier == bytes32(0)) revert NotApproved();
    }
}
