// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

import {IModelRegistry} from "./interfaces/IModelRegistry.sol";
import {ModelHubSpec} from "./interfaces/ModelHubSpec.sol";

/// @title ModelRegistry
/// @notice Permissionless model repositories with immutable on-chain lineage (Model Tree) and
///         linear, append-only commit histories. Normative behaviour: docs/SPEC.md section 3.
/// @dev Ownerless and immutable: there is no global owner, admin, pauser, upgrade path, fee,
///      allow-list or deny-list, and no function removes or rewrites a repository or a commit.
///      The only privileged accounts are a repository's cold owner and hot maintainer, and their
///      power ends at their own repository.
///
///      The contract makes exactly one kind of external call: the ERC-1271 `isValidSignature`
///      STATICCALL that `SignatureChecker` issues from `pushCommitBySig`. It runs after every
///      check and before any state is written, and being static it cannot change state here or
///      anywhere else, so no reentrancy guard is needed.
contract ModelRegistry is IModelRegistry, EIP712 {
    /// @notice The most ids one call of a `*Page` view returns.
    uint256 public constant MAX_PAGE_SIZE = 100;

    /// @notice `signer` advanced its own nonce for `repoId` to `newNonce` without pushing.
    event NonceInvalidated(bytes32 indexed repoId, address indexed signer, uint256 newNonce);

    mapping(bytes32 repoId => Repo) private _repos;
    mapping(bytes32 repoId => string) private _slugs;
    bytes32[] private _repoIds;
    mapping(bytes32 repoId => bytes32[]) private _derivatives;

    mapping(bytes32 commitHash => Commit) private _commits;
    mapping(bytes32 repoId => bytes32[]) private _history;

    mapping(bytes32 repoId => mapping(address signer => uint256)) private _nonces;

    constructor() EIP712(ModelHubSpec.REGISTRY_NAME, ModelHubSpec.REGISTRY_VERSION) {}

    // ----------------------------------------------------------- repositories

    /// @inheritdoc IModelRegistry
    function createRepo(string calldata slug, bytes32 baseRepoId, ModelRelation relation)
        external
        returns (bytes32 repoId)
    {
        // The length is checked on calldata first so an oversized slug is never copied to memory.
        if (bytes(slug).length > ModelHubSpec.MAX_SLUG_LENGTH || !ModelHubSpec.isValidSlug(slug)) {
            revert InvalidSlug();
        }
        repoId = ModelHubSpec.repoId(slug);
        if (_exists(repoId)) revert RepoAlreadyExists(repoId);
        if (!ModelHubSpec.relationAllowsBase(uint8(relation), baseRepoId)) {
            if (relation == ModelRelation.BASE) revert BaseRepoNotAllowed();
            revert BaseRepoRequired();
        }
        if (baseRepoId != bytes32(0)) {
            if (!_exists(baseRepoId)) revert BaseRepoNotFound(baseRepoId);
            _derivatives[baseRepoId].push(repoId);
        }

        Repo storage r = _repos[repoId];
        r.owner = msg.sender;
        r.roleEpoch = ModelHubSpec.INITIAL_ROLE_EPOCH;
        r.createdAt = uint64(block.timestamp);
        r.relation = relation;
        r.baseRepoId = baseRepoId;
        _slugs[repoId] = slug;
        _repoIds.push(repoId);

        emit RepoCreated(repoId, msg.sender, baseRepoId, relation, slug);
    }

    /// @inheritdoc IModelRegistry
    function transferRepoOwnership(bytes32 repoId, address newOwner) external {
        Repo storage r = _ownedRepo(repoId);
        r.pendingOwner = newOwner;
        emit RepoOwnershipTransferStarted(repoId, msg.sender, newOwner);
    }

    /// @inheritdoc IModelRegistry
    function acceptRepoOwnership(bytes32 repoId) external {
        Repo storage r = _repo(repoId);
        // msg.sender is never zero, so an unset pending owner can never be accepted.
        if (r.pendingOwner != msg.sender) revert NotPendingRepoOwner(repoId, msg.sender);

        address previousOwner = r.owner;
        address previousMaintainer = r.maintainer;
        r.owner = msg.sender;
        r.pendingOwner = address(0);
        emit RepoOwnershipTransferred(repoId, previousOwner, msg.sender);
        if (previousMaintainer != address(0)) {
            // A new cold owner does not inherit the previous owner's hot key.
            r.maintainer = address(0);
            emit RepoMaintainerSet(repoId, previousMaintainer, address(0));
        }
        _bumpEpoch(repoId, r);
    }

    /// @inheritdoc IModelRegistry
    function setMaintainer(bytes32 repoId, address maintainer) external {
        Repo storage r = _ownedRepo(repoId);
        address previousMaintainer = r.maintainer;
        r.maintainer = maintainer;
        emit RepoMaintainerSet(repoId, previousMaintainer, maintainer);
        // Always bumped, also for an unchanged value: this is the owner's "revoke every
        // outstanding signed push" switch.
        _bumpEpoch(repoId, r);
    }

    // ---------------------------------------------------------------- commits

    /// @inheritdoc IModelRegistry
    function pushCommit(bytes32 repoId, bytes32 parentHash, string calldata manifestCID, string calldata changelogURI)
        external
        returns (bytes32 commitHash)
    {
        _checkPush(repoId, msg.sender, parentHash, bytes(manifestCID).length, bytes(changelogURI).length);
        return _appendCommit(repoId, parentHash, manifestCID, changelogURI, msg.sender);
    }

    /// @inheritdoc IModelRegistry
    function pushCommitBySig(
        bytes32 repoId,
        bytes32 parentHash,
        string calldata manifestCID,
        string calldata changelogURI,
        address signer,
        uint256 deadline,
        bytes calldata signature
    ) external returns (bytes32 commitHash) {
        _repo(repoId);
        if (block.timestamp > deadline) revert SignatureExpired(deadline);
        // The signer must hold a role now, at execution; having held one at signing time is not enough.
        _checkPush(repoId, signer, parentHash, bytes(manifestCID).length, bytes(changelogURI).length);
        return _pushSigned(repoId, parentHash, manifestCID, changelogURI, signer, deadline, signature);
    }

    /// @notice Void every `PushCommit` signature `msg.sender` has outstanding for `repoId` by
    ///         advancing its own nonce. Not in `IModelRegistry` (audit finding REG-01,
    ///         docs/audit/registry.md).
    /// @dev Without this a hot maintainer key could only withdraw a signed push by appending a
    ///      commit to the permanent history or by asking the cold owner to bump the role epoch.
    ///      A caller moves its own nonce and nobody else's, so it cannot be used to grief another
    ///      signer; it grants no role and writes nothing else.
    /// @return newNonce The caller's nonce for `repoId` after the call.
    function invalidateNonce(bytes32 repoId) external returns (uint256 newNonce) {
        _repo(repoId);
        unchecked {
            // Cannot overflow: one increment per call.
            newNonce = ++_nonces[repoId][msg.sender];
        }
        emit NonceInvalidated(repoId, msg.sender, newNonce);
    }

    // ------------------------------------------------------------------ views

    /// @inheritdoc IModelRegistry
    function repoIdOf(string calldata slug) external pure returns (bytes32) {
        return ModelHubSpec.repoId(slug);
    }

    /// @inheritdoc IModelRegistry
    function repoExists(bytes32 repoId) external view returns (bool) {
        return _exists(repoId);
    }

    /// @inheritdoc IModelRegistry
    /// @dev Reverts with `RepoNotFound` for an unknown repository.
    function getRepo(bytes32 repoId) external view returns (Repo memory) {
        return _repo(repoId);
    }

    /// @inheritdoc IModelRegistry
    /// @dev Reverts with `RepoNotFound` for an unknown repository.
    function slugOf(bytes32 repoId) external view returns (string memory) {
        _repo(repoId);
        return _slugs[repoId];
    }

    /// @inheritdoc IModelRegistry
    function repoCount() external view returns (uint256) {
        return _repoIds.length;
    }

    /// @inheritdoc IModelRegistry
    function repoIdAt(uint256 index) external view returns (bytes32) {
        return _at(_repoIds, index);
    }

    /// @inheritdoc IModelRegistry
    /// @dev Zero for an unknown repository.
    function derivativeCount(bytes32 repoId) external view returns (uint256) {
        return _derivatives[repoId].length;
    }

    /// @inheritdoc IModelRegistry
    function derivativeAt(bytes32 repoId, uint256 index) external view returns (bytes32) {
        return _at(_derivatives[repoId], index);
    }

    /// @inheritdoc IModelRegistry
    function commitExists(bytes32 commitHash) external view returns (bool) {
        return _commits[commitHash].repoId != bytes32(0);
    }

    /// @inheritdoc IModelRegistry
    /// @dev Reverts with `CommitNotFound` for an unknown commit.
    function getCommit(bytes32 commitHash) external view returns (Commit memory) {
        Commit storage c = _commits[commitHash];
        if (c.repoId == bytes32(0)) revert CommitNotFound(commitHash);
        return c;
    }

    /// @inheritdoc IModelRegistry
    /// @dev Zero for an unknown commit.
    function repoOfCommit(bytes32 commitHash) external view returns (bytes32) {
        return _commits[commitHash].repoId;
    }

    /// @inheritdoc IModelRegistry
    /// @dev Zero for an unknown repository.
    function commitCount(bytes32 repoId) external view returns (uint256) {
        return _repos[repoId].commitCount;
    }

    /// @inheritdoc IModelRegistry
    function commitHashAt(bytes32 repoId, uint256 index) external view returns (bytes32) {
        return _at(_history[repoId], index);
    }

    /// @inheritdoc IModelRegistry
    /// @dev Zero for an unknown repository and for one without commits.
    function headOf(bytes32 repoId) external view returns (bytes32) {
        return _repos[repoId].headCommitHash;
    }

    /// @inheritdoc IModelRegistry
    /// @dev Reverts with `RepoNotFound` for an unknown repository. `parentHash` is not compared
    ///      with the head here; `pushCommit` does that.
    function computeCommitHash(
        bytes32 repoId,
        bytes32 parentHash,
        string calldata manifestCID,
        string calldata changelogURI
    ) external view returns (bytes32) {
        return _commitHash(repoId, parentHash, _repo(repoId).commitCount, manifestCID, changelogURI);
    }

    /// @inheritdoc IModelRegistry
    function isRepoWriter(bytes32 repoId, address account) external view returns (bool) {
        return _isWriter(_repos[repoId], account);
    }

    /// @inheritdoc IModelRegistry
    function nonces(bytes32 repoId, address signer) external view returns (uint256) {
        return _nonces[repoId][signer];
    }

    /// @inheritdoc IModelRegistry
    /// @dev Zero for an unknown repository; an existing one is never below 1.
    function roleEpoch(bytes32 repoId) external view returns (uint64) {
        return _repos[repoId].roleEpoch;
    }

    /// @inheritdoc IModelRegistry
    // solhint-disable-next-line func-name-mixedcase
    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @inheritdoc IModelRegistry
    /// @dev Reverts with `RepoNotFound` for an unknown repository, so nobody is handed a digest
    ///      for a role epoch that does not exist.
    function hashPushCommit(
        bytes32 repoId,
        bytes32 parentHash,
        string calldata manifestCID,
        string calldata changelogURI,
        address signer,
        uint256 deadline
    ) external view returns (bytes32) {
        _repo(repoId);
        return _pushDigest(repoId, parentHash, manifestCID, changelogURI, signer, deadline);
    }

    // ---------------------------------------------------- bounded page views

    /// @notice Up to `limit` (at most `MAX_PAGE_SIZE`) repository ids in creation order from
    ///         `offset`. Empty when `offset` is at or past the end.
    function repoIdsPage(uint256 offset, uint256 limit) external view returns (bytes32[] memory) {
        return _page(_repoIds, offset, limit);
    }

    /// @notice As `repoIdsPage`, over the repositories that name `repoId` as their base.
    function derivativesPage(bytes32 repoId, uint256 offset, uint256 limit) external view returns (bytes32[] memory) {
        return _page(_derivatives[repoId], offset, limit);
    }

    /// @notice As `repoIdsPage`, over the commit hashes of `repoId` from its first commit.
    function commitHashesPage(bytes32 repoId, uint256 offset, uint256 limit) external view returns (bytes32[] memory) {
        return _page(_history[repoId], offset, limit);
    }

    // --------------------------------------------------------------- internal

    function _exists(bytes32 repoId) private view returns (bool) {
        // createRepo sets the owner to msg.sender, which is never zero, and nothing clears it.
        return _repos[repoId].owner != address(0);
    }

    function _repo(bytes32 repoId) private view returns (Repo storage r) {
        r = _repos[repoId];
        if (r.owner == address(0)) revert RepoNotFound(repoId);
    }

    function _ownedRepo(bytes32 repoId) private view returns (Repo storage r) {
        r = _repo(repoId);
        if (r.owner != msg.sender) revert NotRepoOwner(repoId, msg.sender);
    }

    function _isWriter(Repo storage r, address account) private view returns (bool) {
        // The zero check keeps an unset maintainer (and an unknown repository) from matching.
        return account != address(0) && (account == r.owner || account == r.maintainer);
    }

    function _bumpEpoch(bytes32 repoId, Repo storage r) private {
        uint64 epoch = r.roleEpoch + 1;
        r.roleEpoch = epoch;
        emit RoleEpochBumped(repoId, epoch);
    }

    /// @dev The checks pushCommit and pushCommitBySig share, in the order of SPEC 3.5. Lengths
    ///      are taken from calldata so an oversized string is refused before it is copied.
    function _checkPush(bytes32 repoId, address author, bytes32 parentHash, uint256 cidLength, uint256 uriLength)
        private
        view
    {
        Repo storage r = _repo(repoId);
        if (!_isWriter(r, author)) revert NotRepoWriter(repoId, author);
        if (cidLength < ModelHubSpec.MIN_CID_LENGTH || cidLength > ModelHubSpec.MAX_CID_LENGTH) {
            revert InvalidManifestCID();
        }
        if (uriLength > ModelHubSpec.MAX_CHANGELOG_URI_LENGTH) revert InvalidChangelogURI();
        // Linear history: a push built on anything but the current head is stale.
        bytes32 head = r.headCommitHash;
        if (parentHash != head) revert ParentMismatch(repoId, head, parentHash);
    }

    function _pushSigned(
        bytes32 repoId,
        bytes32 parentHash,
        string memory manifestCID,
        string memory changelogURI,
        address signer,
        uint256 deadline,
        bytes memory signature
    ) private returns (bytes32) {
        if (!SignatureChecker.isValidSignatureNow(
                signer, _pushDigest(repoId, parentHash, manifestCID, changelogURI, signer, deadline), signature
            )) revert InvalidSignature();
        unchecked {
            // Cannot overflow: one increment per accepted push.
            ++_nonces[repoId][signer];
        }
        return _appendCommit(repoId, parentHash, manifestCID, changelogURI, signer);
    }

    function _pushDigest(
        bytes32 repoId,
        bytes32 parentHash,
        string memory manifestCID,
        string memory changelogURI,
        address signer,
        uint256 deadline
    ) private view returns (bytes32) {
        // Read first: with the legacy code generator these storage reads do not fit on the stack
        // once the eight arguments are being pushed.
        uint256 nonce = _nonces[repoId][signer];
        uint64 epoch = _repos[repoId].roleEpoch;
        return _hashTypedDataV4(
            ModelHubSpec.pushCommitStructHash(
                repoId, parentHash, manifestCID, changelogURI, signer, nonce, deadline, epoch
            )
        );
    }

    function _commitHash(
        bytes32 repoId,
        bytes32 parentHash,
        uint64 index,
        string memory manifestCID,
        string memory changelogURI
    ) private view returns (bytes32) {
        return ModelHubSpec.commitHash(
            block.chainid, address(this), repoId, parentHash, index, manifestCID, changelogURI
        );
    }

    /// @dev Callers have run `_checkPush`. The hash covers the repository, the parent and the
    ///      index, so it is new to the whole registry and the slot written here is always empty.
    function _appendCommit(
        bytes32 repoId,
        bytes32 parentHash,
        string memory manifestCID,
        string memory changelogURI,
        address author
    ) private returns (bytes32 commitHash) {
        Repo storage r = _repos[repoId];
        uint64 index = r.commitCount;
        commitHash = _commitHash(repoId, parentHash, index, manifestCID, changelogURI);

        Commit storage c = _commits[commitHash];
        c.commitHash = commitHash;
        c.parentHash = parentHash;
        c.repoId = repoId;
        c.index = index;
        c.timestamp = uint64(block.timestamp);
        c.author = author;
        c.manifestCID = manifestCID;
        c.changelogURI = changelogURI;

        _history[repoId].push(commitHash);
        r.headCommitHash = commitHash;
        r.commitCount = index + 1;

        emit CommitPushed(
            repoId, commitHash, parentHash, author, index, uint64(block.timestamp), manifestCID, changelogURI
        );
    }

    function _at(bytes32[] storage list, uint256 index) private view returns (bytes32) {
        uint256 length = list.length;
        if (index >= length) revert IndexOutOfBounds(index, length);
        return list[index];
    }

    function _page(bytes32[] storage list, uint256 offset, uint256 limit) private view returns (bytes32[] memory page) {
        uint256 length = list.length;
        if (offset >= length) return new bytes32[](0);
        uint256 size = length - offset;
        if (size > limit) size = limit;
        if (size > MAX_PAGE_SIZE) size = MAX_PAGE_SIZE;
        page = new bytes32[](size);
        for (uint256 i = 0; i < size; ++i) {
            page[i] = list[offset + i];
        }
    }
}
