// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The two IModelRegistry views SecurityStaking and AgentReputationAdapter are allowed to
///         call (docs/SPEC.md section 3.8), with a test-only setter. Cast its address to
///         IModelRegistry at the call site.
contract MockModelRegistry {
    mapping(bytes32 => bytes32) private _repoOf;
    mapping(bytes32 => bool) private _exists;

    function setCommit(bytes32 commitHash, bytes32 repoId) external {
        _exists[commitHash] = true;
        _repoOf[commitHash] = repoId;
    }

    function commitExists(bytes32 commitHash) external view returns (bool) {
        return _exists[commitHash];
    }

    function repoOfCommit(bytes32 commitHash) external view returns (bytes32) {
        return _repoOf[commitHash];
    }
}
