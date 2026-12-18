// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IModelRegistry
/// @notice ABI of ModelRegistry: permissionless model repositories with on-chain lineage and
///         linear, append-only commit histories. Normative behaviour: docs/SPEC.md section 3.
/// @dev The contract has no global owner, no pause, no delete, no blacklist and no upgrade path.
///      Constructor: `constructor()` with no arguments. EIP-712 domain: name "ModelRegistry",
///      version "1", the chain id and the contract's own address.
interface IModelRegistry {
    // ------------------------------------------------------------------ types

    /// @dev Encoded as uint8 0..4 in this order. BASE has no base repository.
    enum ModelRelation {
        BASE,
        FINETUNE,
        QUANTIZED,
        ADAPTER,
        MERGE
    }

    struct Repo {
        address owner; // cold REPO_OWNER
        address pendingOwner; // set by transferRepoOwnership, cleared by acceptRepoOwnership
        address maintainer; // hot REPO_MAINTAINER, zero when unset
        uint64 roleEpoch; // starts at 1, +1 on every accepted owner transfer and on every setMaintainer call
        uint64 createdAt;
        uint64 commitCount;
        ModelRelation relation;
        bytes32 baseRepoId; // zero for BASE
        bytes32 headCommitHash; // zero while the repository has no commit
    }

    struct Commit {
        bytes32 commitHash;
        bytes32 parentHash; // zero for the first commit of a repository
        bytes32 repoId;
        uint64 index; // position in the repository's history, from 0
        uint64 timestamp;
        address author; // the owner or maintainer that authorised the push
        string manifestCID;
        string changelogURI;
    }

    // ----------------------------------------------------------------- events

    event RepoCreated(
        bytes32 indexed repoId, address indexed owner, bytes32 indexed baseRepoId, ModelRelation relation, string slug
    );
    event CommitPushed(
        bytes32 indexed repoId,
        bytes32 indexed commitHash,
        bytes32 indexed parentHash,
        address author,
        uint64 index,
        uint64 timestamp,
        string manifestCID,
        string changelogURI
    );
    event RepoOwnershipTransferStarted(bytes32 indexed repoId, address indexed owner, address indexed pendingOwner);
    event RepoOwnershipTransferred(bytes32 indexed repoId, address indexed previousOwner, address indexed newOwner);
    event RepoMaintainerSet(bytes32 indexed repoId, address indexed previousMaintainer, address indexed newMaintainer);
    event RoleEpochBumped(bytes32 indexed repoId, uint64 roleEpoch);
    /// @notice `signer` advanced its own `PushCommit` nonce for `repoId` to `newNonce` (REG-01).
    event NonceInvalidated(bytes32 indexed repoId, address indexed signer, uint256 newNonce);

    // ----------------------------------------------------------------- errors

    error InvalidSlug();
    error RepoAlreadyExists(bytes32 repoId);
    error RepoNotFound(bytes32 repoId);
    error BaseRepoNotAllowed();
    error BaseRepoRequired();
    error BaseRepoNotFound(bytes32 baseRepoId);
    error NotRepoOwner(bytes32 repoId, address account);
    error NotPendingRepoOwner(bytes32 repoId, address account);
    error NotRepoWriter(bytes32 repoId, address account);
    error ParentMismatch(bytes32 repoId, bytes32 expectedParent, bytes32 suppliedParent);
    error InvalidManifestCID();
    error InvalidChangelogURI();
    error SignatureExpired(uint256 deadline);
    error InvalidSignature();
    error CommitNotFound(bytes32 commitHash);
    error IndexOutOfBounds(uint256 index, uint256 length);

    // ----------------------------------------------------------- repositories

    /// @notice Create a repository. `msg.sender` becomes its owner; it has no maintainer.
    /// @return repoId keccak256(bytes(slug))
    function createRepo(string calldata slug, bytes32 baseRepoId, ModelRelation relation)
        external
        returns (bytes32 repoId);

    /// @notice Owner only. Start (or, with the zero address, cancel) a two-step ownership transfer.
    function transferRepoOwnership(bytes32 repoId, address newOwner) external;

    /// @notice Pending owner only. Completes the transfer, clears the maintainer, bumps the epoch.
    function acceptRepoOwnership(bytes32 repoId) external;

    /// @notice Owner only. Set or (with the zero address) clear the hot maintainer; bumps the epoch.
    function setMaintainer(bytes32 repoId, address maintainer) external;

    // ---------------------------------------------------------------- commits

    /// @notice Append a commit. `msg.sender` must be the repository's owner or maintainer and
    ///         `parentHash` must be the repository's current head (zero for the first commit).
    function pushCommit(bytes32 repoId, bytes32 parentHash, string calldata manifestCID, string calldata changelogURI)
        external
        returns (bytes32 commitHash);

    /// @notice Append a commit authorised by `signer`'s EIP-712 `PushCommit` signature, checked
    ///         with SignatureChecker (ECDSA for an EOA, ERC-1271 for a contract). Anyone may relay.
    ///         The signature covers the repository, the content, `signer`, `signer`'s current nonce
    ///         for this repository, `deadline` and the repository's current role epoch.
    function pushCommitBySig(
        bytes32 repoId,
        bytes32 parentHash,
        string calldata manifestCID,
        string calldata changelogURI,
        address signer,
        uint256 deadline,
        bytes calldata signature
    ) external returns (bytes32 commitHash);

    // ------------------------------------------------------------------ views

    function repoIdOf(string calldata slug) external pure returns (bytes32);

    function repoExists(bytes32 repoId) external view returns (bool);

    function getRepo(bytes32 repoId) external view returns (Repo memory);

    function slugOf(bytes32 repoId) external view returns (string memory);

    function repoCount() external view returns (uint256);

    function repoIdAt(uint256 index) external view returns (bytes32);

    /// @notice Model Tree: how many repositories name `repoId` as their base, and which.
    function derivativeCount(bytes32 repoId) external view returns (uint256);

    function derivativeAt(bytes32 repoId, uint256 index) external view returns (bytes32);

    function commitExists(bytes32 commitHash) external view returns (bool);

    function getCommit(bytes32 commitHash) external view returns (Commit memory);

    function repoOfCommit(bytes32 commitHash) external view returns (bytes32);

    function commitCount(bytes32 repoId) external view returns (uint256);

    function commitHashAt(bytes32 repoId, uint256 index) external view returns (bytes32);

    function headOf(bytes32 repoId) external view returns (bytes32);

    /// @notice The hash the next commit of `repoId` would get for this content.
    function computeCommitHash(
        bytes32 repoId,
        bytes32 parentHash,
        string calldata manifestCID,
        string calldata changelogURI
    ) external view returns (bytes32);

    function isRepoWriter(bytes32 repoId, address account) external view returns (bool);

    function nonces(bytes32 repoId, address signer) external view returns (uint256);

    /// @notice Void every `PushCommit` signature `msg.sender` has outstanding for `repoId` by
    ///         advancing its own nonce (REG-01). Grants no role and touches no other signer.
    function invalidateNonce(bytes32 repoId) external returns (uint256 newNonce);

    /// @notice Up to `limit` (capped at 100) repository ids in creation order from `offset`;
    ///         empty when `offset` is at or past the end.
    function repoIdsPage(uint256 offset, uint256 limit) external view returns (bytes32[] memory);

    /// @notice As `repoIdsPage`, over the repositories that name `repoId` as their base.
    function derivativesPage(bytes32 repoId, uint256 offset, uint256 limit) external view returns (bytes32[] memory);

    /// @notice As `repoIdsPage`, over the commit hashes of `repoId` from its first commit.
    function commitHashesPage(bytes32 repoId, uint256 offset, uint256 limit) external view returns (bytes32[] memory);

    function roleEpoch(bytes32 repoId) external view returns (uint64);

    function DOMAIN_SEPARATOR() external view returns (bytes32);

    /// @notice The EIP-712 digest `signer` must sign for `pushCommitBySig` right now.
    function hashPushCommit(
        bytes32 repoId,
        bytes32 parentHash,
        string calldata manifestCID,
        string calldata changelogURI,
        address signer,
        uint256 deadline
    ) external view returns (bytes32);
}
