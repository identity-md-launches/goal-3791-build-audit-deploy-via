// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";

import {ModelRegistry} from "../../src/ModelRegistry.sol";
import {IModelRegistry} from "../../src/interfaces/IModelRegistry.sol";
import {ModelHubSpec} from "../../src/interfaces/ModelHubSpec.sol";
import {MockERC1271Wallet} from "../mocks/MockERC1271Wallet.sol";
import {ScriptedWallet, ReentrantWallet, ObservingWallet} from "./RegistryWallets.sol";

/// @dev Shared fixture: one registry, one BASE repository owned by an EOA, and signing helpers.
abstract contract RegistryFixture is Test {
    uint256 internal constant SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    string internal constant SLUG = "org/base-7b";
    string internal constant CID = "bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi";
    string internal constant CID2 = "ar://bNbA3TEQVL60xlgCcqdz4ZPHFZ711cZ3hmkpGttDt_U";
    string internal constant URI = "ipfs://bafkreichangelog/CHANGELOG.md";

    ModelRegistry internal reg;
    bytes32 internal repo;

    address internal owner;
    uint256 internal ownerKey;
    address internal maintainer;
    uint256 internal maintainerKey;
    address internal stranger;
    uint256 internal strangerKey;
    address internal relayer = makeAddr("relayer");

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        (owner, ownerKey) = makeAddrAndKey("owner");
        (maintainer, maintainerKey) = makeAddrAndKey("maintainer");
        (stranger, strangerKey) = makeAddrAndKey("stranger");
        reg = new ModelRegistry();
        vm.prank(owner);
        repo = reg.createRepo(SLUG, bytes32(0), IModelRegistry.ModelRelation.BASE);
    }

    // ---------------------------------------------------------------- helpers

    function _create(address who, string memory slug, bytes32 base, IModelRegistry.ModelRelation rel)
        internal
        returns (bytes32 id)
    {
        vm.prank(who);
        id = reg.createRepo(slug, base, rel);
    }

    function _setMaintainer(address m) internal {
        vm.prank(owner);
        reg.setMaintainer(repo, m);
    }

    /// @dev Push on the current head as `who`.
    function _push(address who, bytes32 repoId, string memory cid, string memory uri) internal returns (bytes32 h) {
        bytes32 head = reg.headOf(repoId);
        vm.prank(who);
        h = reg.pushCommit(repoId, head, cid, uri);
    }

    function _signDigest(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev Sign the digest the registry reports for the current nonce and epoch.
    function _sig(
        uint256 key,
        bytes32 repoId,
        bytes32 parent,
        string memory cid,
        string memory uri,
        address signer,
        uint256 deadline
    ) internal view returns (bytes memory) {
        return _signDigest(key, reg.hashPushCommit(repoId, parent, cid, uri, signer, deadline));
    }

    /// @dev The digest docs/SPEC.md 3.6 prescribes for a push to `repo` with changelog `URI`,
    ///      built from the spec library alone with an explicit nonce and epoch.
    function _specDigest(
        bytes32 domain,
        bytes32 parent,
        string memory cid,
        address signer,
        uint256 nonce,
        uint256 deadline,
        uint64 epoch
    ) internal view returns (bytes32) {
        return ModelHubSpec.typedDataHash(domain, _specStruct(parent, cid, signer, nonce, deadline, epoch));
    }

    function _specStruct(
        bytes32 parent,
        string memory cid,
        address signer,
        uint256 nonce,
        uint256 deadline,
        uint64 epoch
    ) internal view returns (bytes32) {
        return ModelHubSpec.pushCommitStructHash(repo, parent, cid, URI, signer, nonce, deadline, epoch);
    }

    function _deadline() internal view returns (uint256) {
        return vm.getBlockTimestamp() + 1 hours;
    }

    /// @dev Relay a signed push as `relayer`.
    function _relay(
        bytes32 repoId,
        bytes32 parent,
        string memory cid,
        string memory uri,
        address signer,
        uint256 deadline,
        bytes memory sig
    ) internal returns (bytes32 h) {
        vm.prank(relayer);
        h = reg.pushCommitBySig(repoId, parent, cid, uri, signer, deadline, sig);
    }

    function _expectInvalidSig(
        bytes32 repoId,
        bytes32 parent,
        string memory cid,
        string memory uri,
        address signer,
        uint256 deadline,
        bytes memory sig
    ) internal {
        vm.expectRevert(IModelRegistry.InvalidSignature.selector);
        reg.pushCommitBySig(repoId, parent, cid, uri, signer, deadline, sig);
    }

    function _str(uint256 len, uint256 salt) internal pure returns (string memory) {
        bytes memory b = new bytes(len);
        for (uint256 i = 0; i < len; ++i) {
            b[i] = bytes1(uint8(0x21 + uint256(keccak256(abi.encode(salt, i))) % 94));
        }
        return string(b);
    }

    function _snapshot(bytes32 commitHash) internal view returns (bytes32) {
        return keccak256(abi.encode(reg.getCommit(commitHash)));
    }

    function _repoSnapshot(bytes32 repoId) internal view returns (bytes32) {
        return keccak256(abi.encode(reg.getRepo(repoId)));
    }
}

// =============================================================================
// Deployment, repositories and lineage
// =============================================================================

contract ModelRegistryRepoTest is RegistryFixture {
    event RepoCreated(
        bytes32 indexed repoId,
        address indexed owner,
        bytes32 indexed baseRepoId,
        IModelRegistry.ModelRelation relation,
        string slug
    );

    function test_Domain_MatchesSpec() public view {
        assertEq(
            reg.DOMAIN_SEPARATOR(), ModelHubSpec.domainSeparator("ModelRegistry", "1", block.chainid, address(reg))
        );
        (, string memory name, string memory version, uint256 chainId, address verifying,,) = reg.eip712Domain();
        assertEq(name, "ModelRegistry");
        assertEq(version, "1");
        assertEq(chainId, block.chainid);
        assertEq(verifying, address(reg));
    }

    function test_Domain_FollowsChainId() public {
        bytes32 before = reg.DOMAIN_SEPARATOR();
        vm.chainId(11155111);
        assertTrue(reg.DOMAIN_SEPARATOR() != before);
        assertEq(reg.DOMAIN_SEPARATOR(), ModelHubSpec.domainSeparator("ModelRegistry", "1", 11155111, address(reg)));
    }

    /// @dev No global owner, pause, upgrade, delete or blacklist entry point exists, and the
    ///      contract cannot hold ETH.
    function test_NoAdminSurface() public {
        bytes[11] memory probes = [
            abi.encodeWithSignature("owner()"),
            abi.encodeWithSignature("renounceOwnership()"),
            abi.encodeWithSignature("transferOwnership(address)", address(this)),
            abi.encodeWithSignature("pause()"),
            abi.encodeWithSignature("unpause()"),
            abi.encodeWithSignature("paused()"),
            abi.encodeWithSignature("upgradeTo(address)", address(this)),
            abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(this), ""),
            abi.encodeWithSignature("deleteRepo(bytes32)", repo),
            abi.encodeWithSignature("blacklist(address)", owner),
            abi.encodeWithSignature("proxiableUUID()")
        ];
        for (uint256 i = 0; i < probes.length; ++i) {
            vm.prank(owner);
            (bool ok,) = address(reg).call(probes[i]);
            assertFalse(ok, "admin selector exists");
        }
        vm.deal(address(this), 1 ether);
        (bool paid,) = address(reg).call{value: 1}("");
        assertFalse(paid, "accepts ETH");
    }

    function test_CreateBase_StateAndEvent() public {
        bytes32 id = keccak256(bytes("acme/llm"));
        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoCreated(id, stranger, bytes32(0), IModelRegistry.ModelRelation.BASE, "acme/llm");
        assertEq(_create(stranger, "acme/llm", bytes32(0), IModelRegistry.ModelRelation.BASE), id);

        IModelRegistry.Repo memory r = reg.getRepo(id);
        assertEq(r.owner, stranger);
        assertEq(r.pendingOwner, address(0));
        assertEq(r.maintainer, address(0));
        assertEq(r.roleEpoch, 1);
        assertEq(r.createdAt, vm.getBlockTimestamp());
        assertEq(r.commitCount, 0);
        assertEq(uint8(r.relation), 0);
        assertEq(r.baseRepoId, bytes32(0));
        assertEq(r.headCommitHash, bytes32(0));

        assertTrue(reg.repoExists(id));
        assertEq(reg.slugOf(id), "acme/llm");
        assertEq(reg.repoIdOf("acme/llm"), id);
        assertEq(reg.repoCount(), 2);
        assertEq(reg.repoIdAt(0), repo);
        assertEq(reg.repoIdAt(1), id);
        assertEq(reg.roleEpoch(id), 1);
        assertEq(reg.headOf(id), bytes32(0));
        assertEq(reg.commitCount(id), 0);
        assertEq(reg.derivativeCount(id), 0);
        assertTrue(reg.isRepoWriter(id, stranger));
        assertFalse(reg.isRepoWriter(id, owner));
    }

    function test_CreateEveryDerivedRelation() public {
        string[4] memory slugs = ["org/base-7b-ft", "org/base-7b-q4", "org/base-7b-lora", "org/base-7b-merge"];
        for (uint8 rel = 1; rel <= 4; ++rel) {
            bytes32 id = keccak256(bytes(slugs[rel - 1]));
            vm.expectEmit(true, true, true, true, address(reg));
            emit RepoCreated(id, stranger, repo, IModelRegistry.ModelRelation(rel), slugs[rel - 1]);
            assertEq(_create(stranger, slugs[rel - 1], repo, IModelRegistry.ModelRelation(rel)), id);

            IModelRegistry.Repo memory r = reg.getRepo(id);
            assertEq(uint8(r.relation), rel);
            assertEq(r.baseRepoId, repo);
            assertEq(r.owner, stranger);
            assertEq(reg.derivativeCount(repo), rel);
            assertEq(reg.derivativeAt(repo, rel - 1), id);
        }
        // The base is untouched by its derivatives and they do not grant rights over it.
        assertEq(reg.getRepo(repo).owner, owner);
        assertFalse(reg.isRepoWriter(repo, stranger));
        assertEq(reg.repoCount(), 5);
    }

    function test_Lineage_IsAForestAndImmutable() public {
        bytes32 ft = _create(stranger, "ft1", repo, IModelRegistry.ModelRelation.FINETUNE);
        bytes32 q = _create(maintainer, "ft1.q8", ft, IModelRegistry.ModelRelation.QUANTIZED);
        bytes32 m = _create(owner, "merge", q, IModelRegistry.ModelRelation.MERGE);
        bytes32 a = _create(owner, "adapter", ft, IModelRegistry.ModelRelation.ADAPTER);

        assertEq(reg.getRepo(q).baseRepoId, ft);
        assertEq(reg.getRepo(m).baseRepoId, q);
        assertEq(reg.derivativeCount(repo), 1);
        assertEq(reg.derivativeCount(ft), 2);
        assertEq(reg.derivativeAt(ft, 0), q);
        assertEq(reg.derivativeAt(ft, 1), a);
        assertEq(reg.derivativeCount(q), 1);
        assertEq(reg.derivativeCount(m), 0);

        // Walking up from any repository reaches a BASE in at most repoCount steps.
        bytes32 cursor = m;
        uint256 steps;
        while (reg.getRepo(cursor).baseRepoId != bytes32(0)) {
            cursor = reg.getRepo(cursor).baseRepoId;
            assertLt(++steps, reg.repoCount());
        }
        assertEq(cursor, repo);
        assertEq(uint8(reg.getRepo(cursor).relation), 0);

        // Role changes and commits leave relation and base alone.
        vm.prank(stranger);
        reg.setMaintainer(ft, maintainer);
        _push(stranger, ft, CID, URI);
        IModelRegistry.Repo memory r = reg.getRepo(ft);
        assertEq(uint8(r.relation), 1);
        assertEq(r.baseRepoId, repo);
    }

    function test_Create_RevertBaseRepoNotAllowed() public {
        vm.expectRevert(IModelRegistry.BaseRepoNotAllowed.selector);
        _create(stranger, "new-base", repo, IModelRegistry.ModelRelation.BASE);
        // Also when the named base does not exist: the relation rule comes first.
        vm.expectRevert(IModelRegistry.BaseRepoNotAllowed.selector);
        _create(stranger, "new-base", keccak256("nope"), IModelRegistry.ModelRelation.BASE);
    }

    function test_Create_RevertBaseRepoRequired() public {
        for (uint8 rel = 1; rel <= 4; ++rel) {
            vm.expectRevert(IModelRegistry.BaseRepoRequired.selector);
            _create(stranger, "derived", bytes32(0), IModelRegistry.ModelRelation(rel));
        }
    }

    function test_Create_RevertBaseRepoNotFound() public {
        bytes32 missing = keccak256("missing");
        for (uint8 rel = 1; rel <= 4; ++rel) {
            vm.expectRevert(abi.encodeWithSelector(IModelRegistry.BaseRepoNotFound.selector, missing));
            _create(stranger, "derived", missing, IModelRegistry.ModelRelation(rel));
        }
        assertEq(reg.derivativeCount(missing), 0);
    }

    function test_Create_CannotBeItsOwnBase() public {
        bytes32 self = keccak256(bytes("selfie"));
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.BaseRepoNotFound.selector, self));
        _create(stranger, "selfie", self, IModelRegistry.ModelRelation.FINETUNE);
        assertFalse(reg.repoExists(self));
    }

    function test_Create_RevertDuplicateSlug() public {
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoAlreadyExists.selector, repo));
        _create(owner, SLUG, bytes32(0), IModelRegistry.ModelRelation.BASE);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoAlreadyExists.selector, repo));
        _create(stranger, SLUG, bytes32(0), IModelRegistry.ModelRelation.BASE);
        // Existence is reported before lineage problems.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoAlreadyExists.selector, repo));
        _create(stranger, SLUG, bytes32(0), IModelRegistry.ModelRelation.FINETUNE);
        assertEq(reg.getRepo(repo).owner, owner);
        assertEq(reg.repoCount(), 1);
    }

    function test_Create_RevertRelationOutOfRange() public {
        (bool ok,) =
            address(reg).call(abi.encodeWithSelector(IModelRegistry.createRepo.selector, "fine-slug", repo, uint8(5)));
        assertFalse(ok);
        assertFalse(reg.repoExists(keccak256("fine-slug")));
    }

    function test_Create_RevertInvalidSlugs() public {
        string[14] memory bad = [
            "", "a", "ab", "Abc", "abC", "a b", "-abc", "abc-", ".abc", "abc/", "_ab", unicode"abé", "ab\x00cd", "a:b"
        ];
        for (uint256 i = 0; i < bad.length; ++i) {
            vm.expectRevert(IModelRegistry.InvalidSlug.selector);
            _create(stranger, bad[i], bytes32(0), IModelRegistry.ModelRelation.BASE);
        }
        vm.expectRevert(IModelRegistry.InvalidSlug.selector);
        _create(stranger, string(_filled(97)), bytes32(0), IModelRegistry.ModelRelation.BASE);
        vm.expectRevert(IModelRegistry.InvalidSlug.selector);
        _create(stranger, string(_filled(50_000)), bytes32(0), IModelRegistry.ModelRelation.BASE);
        // An invalid slug is reported before anything about the base.
        vm.expectRevert(IModelRegistry.InvalidSlug.selector);
        _create(stranger, "BAD", keccak256("missing"), IModelRegistry.ModelRelation.FINETUNE);
        assertEq(reg.repoCount(), 1);
    }

    function test_Create_AcceptsBoundarySlugs() public {
        string[5] memory good = ["abc", "0-9", "a-_./9", "org/model-7b.q4_k_m", "a//b"];
        for (uint256 i = 0; i < good.length; ++i) {
            bytes32 id = _create(stranger, good[i], bytes32(0), IModelRegistry.ModelRelation.BASE);
            assertEq(reg.slugOf(id), good[i]);
        }
        string memory longest = string(_filled(96));
        assertEq(reg.slugOf(_create(stranger, longest, bytes32(0), IModelRegistry.ModelRelation.BASE)), longest);
    }

    function testFuzz_Create_ArbitraryBytesFollowSpecRule(bytes memory raw) public {
        string memory slug = string(raw);
        bytes32 id = keccak256(raw);
        if (ModelHubSpec.isValidSlug(slug) && id != repo) {
            assertEq(_create(stranger, slug, bytes32(0), IModelRegistry.ModelRelation.BASE), id);
            assertEq(reg.slugOf(id), slug);
        } else if (id != repo) {
            vm.expectRevert(IModelRegistry.InvalidSlug.selector);
            _create(stranger, slug, bytes32(0), IModelRegistry.ModelRelation.BASE);
        }
    }

    function testFuzz_Create_GeneratedSlugs(uint256 seed, uint8 len, uint8 poisonAt, bytes1 poison) public {
        bytes memory alphabet = "abcdefghijklmnopqrstuvwxyz0123456789-_./";
        uint256 n = bound(len, 3, 96);
        bytes memory b = new bytes(n);
        for (uint256 i = 0; i < n; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            b[i] = (i == 0 || i == n - 1) ? alphabet[r % 36] : alphabet[r % 40];
        }
        vm.assume(keccak256(b) != repo);
        // A copy with one byte replaced must be judged by the spec rule, never accepted blindly.
        bytes memory p = bytes.concat(b);
        p[bound(poisonAt, 0, n - 1)] = poison;

        bytes32 id = _create(stranger, string(b), bytes32(0), IModelRegistry.ModelRelation.BASE);
        assertEq(id, keccak256(b));
        assertEq(reg.slugOf(id), string(b));

        if (keccak256(p) == keccak256(b)) return;
        if (ModelHubSpec.isValidSlug(string(p))) {
            assertEq(_create(stranger, string(p), id, IModelRegistry.ModelRelation.FINETUNE), keccak256(p));
            assertEq(reg.derivativeAt(id, 0), keccak256(p));
        } else {
            vm.expectRevert(IModelRegistry.InvalidSlug.selector);
            _create(stranger, string(p), id, IModelRegistry.ModelRelation.FINETUNE);
        }
    }

    function test_Views_UnknownRepository() public {
        bytes32 missing = keccak256("missing");
        assertFalse(reg.repoExists(missing));
        assertEq(reg.roleEpoch(missing), 0);
        assertEq(reg.headOf(missing), bytes32(0));
        assertEq(reg.commitCount(missing), 0);
        assertEq(reg.derivativeCount(missing), 0);
        assertEq(reg.nonces(missing, owner), 0);
        assertFalse(reg.isRepoWriter(missing, owner));
        assertFalse(reg.isRepoWriter(missing, address(0)));

        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        reg.getRepo(missing);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        reg.slugOf(missing);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        reg.computeCommitHash(missing, bytes32(0), CID, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        reg.hashPushCommit(missing, bytes32(0), CID, URI, owner, 1);
    }

    function test_Views_IndexOutOfBounds() public {
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.IndexOutOfBounds.selector, 1, 1));
        reg.repoIdAt(1);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.IndexOutOfBounds.selector, 0, 0));
        reg.derivativeAt(repo, 0);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.IndexOutOfBounds.selector, 0, 0));
        reg.commitHashAt(repo, 0);
        _push(owner, repo, CID, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.IndexOutOfBounds.selector, 7, 1));
        reg.commitHashAt(repo, 7);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.IndexOutOfBounds.selector, type(uint256).max, 1));
        reg.commitHashAt(repo, type(uint256).max);
    }

    function test_Pages_AreBoundedAndOrdered() public {
        assertEq(reg.MAX_PAGE_SIZE(), 100);
        for (uint256 i = 0; i < 105; ++i) {
            _create(stranger, string.concat("child-", vm.toString(i)), repo, IModelRegistry.ModelRelation.FINETUNE);
            _push(owner, repo, CID, vm.toString(i));
        }
        bytes32[] memory page = reg.derivativesPage(repo, 0, type(uint256).max);
        assertEq(page.length, 100);
        for (uint256 i = 0; i < page.length; ++i) {
            assertEq(page[i], reg.derivativeAt(repo, i));
        }
        page = reg.derivativesPage(repo, 100, 100);
        assertEq(page.length, 5);
        assertEq(page[4], reg.derivativeAt(repo, 104));
        assertEq(reg.derivativesPage(repo, 105, 10).length, 0);
        assertEq(reg.derivativesPage(repo, 3, 0).length, 0);

        page = reg.commitHashesPage(repo, 2, 3);
        assertEq(page.length, 3);
        assertEq(page[0], reg.commitHashAt(repo, 2));
        assertEq(page[2], reg.commitHashAt(repo, 4));
        assertEq(reg.commitHashesPage(repo, 0, 1000).length, 100);
        assertEq(reg.commitHashesPage(keccak256("missing"), 0, 10).length, 0);

        page = reg.repoIdsPage(0, 2);
        assertEq(page.length, 2);
        assertEq(page[0], repo);
        assertEq(page[1], reg.repoIdAt(1));
        assertEq(reg.repoIdsPage(106, 1).length, 0);
        assertEq(reg.repoIdsPage(105, 500).length, 1);
    }

    function testFuzz_Pages_MatchIndexedReads(uint256 offset, uint256 limit) public {
        for (uint256 i = 0; i < 12; ++i) {
            _push(owner, repo, CID, vm.toString(i));
        }
        bytes32[] memory page = reg.commitHashesPage(repo, offset, limit);
        uint256 expected = offset >= 12 ? 0 : 12 - offset;
        if (expected > limit) expected = limit;
        assertEq(page.length, expected);
        assertLe(page.length, reg.MAX_PAGE_SIZE());
        for (uint256 i = 0; i < page.length; ++i) {
            assertEq(page[i], reg.commitHashAt(repo, offset + i));
        }
    }

    function _filled(uint256 len) private pure returns (bytes memory b) {
        b = new bytes(len);
        for (uint256 i = 0; i < len; ++i) {
            b[i] = "a";
        }
    }
}

// =============================================================================
// Roles: cold owner, hot maintainer
// =============================================================================

contract ModelRegistryRoleTest is RegistryFixture {
    event RepoOwnershipTransferStarted(bytes32 indexed repoId, address indexed owner, address indexed pendingOwner);
    event RepoOwnershipTransferred(bytes32 indexed repoId, address indexed previousOwner, address indexed newOwner);
    event RepoMaintainerSet(bytes32 indexed repoId, address indexed previousMaintainer, address indexed newMaintainer);
    event RoleEpochBumped(bytes32 indexed repoId, uint64 roleEpoch);

    address internal heir = makeAddr("heir");

    function test_IsRepoWriter() public {
        assertTrue(reg.isRepoWriter(repo, owner));
        assertFalse(reg.isRepoWriter(repo, maintainer));
        // The unset maintainer is the zero address and must not make it a writer.
        assertFalse(reg.isRepoWriter(repo, address(0)));
        _setMaintainer(maintainer);
        assertTrue(reg.isRepoWriter(repo, maintainer));
        assertFalse(reg.isRepoWriter(repo, address(0)));
        assertFalse(reg.isRepoWriter(repo, stranger));
    }

    function test_SetMaintainer_SetRotateClear() public {
        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoMaintainerSet(repo, address(0), maintainer);
        vm.expectEmit(true, true, true, true, address(reg));
        emit RoleEpochBumped(repo, 2);
        _setMaintainer(maintainer);
        assertEq(reg.getRepo(repo).maintainer, maintainer);
        assertEq(reg.roleEpoch(repo), 2);

        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoMaintainerSet(repo, maintainer, stranger);
        vm.expectEmit(true, true, true, true, address(reg));
        emit RoleEpochBumped(repo, 3);
        _setMaintainer(stranger);
        assertFalse(reg.isRepoWriter(repo, maintainer));
        assertTrue(reg.isRepoWriter(repo, stranger));

        // The rotated-out key can no longer push; the new one can.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, maintainer));
        vm.prank(maintainer);
        reg.pushCommit(repo, bytes32(0), CID, URI);
        _push(stranger, repo, CID, URI);

        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoMaintainerSet(repo, stranger, address(0));
        _setMaintainer(address(0));
        assertEq(reg.getRepo(repo).maintainer, address(0));
        assertEq(reg.roleEpoch(repo), 4);
        assertFalse(reg.isRepoWriter(repo, stranger));
        assertEq(reg.getRepo(repo).owner, owner);
    }

    function test_SetMaintainer_SameValueStillBumpsEpoch() public {
        _setMaintainer(maintainer);
        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoMaintainerSet(repo, maintainer, maintainer);
        vm.expectEmit(true, true, true, true, address(reg));
        emit RoleEpochBumped(repo, 3);
        _setMaintainer(maintainer);
        assertEq(reg.roleEpoch(repo), 3);
        _setMaintainer(address(0));
        _setMaintainer(address(0));
        assertEq(reg.roleEpoch(repo), 5);
    }

    function test_SetMaintainer_OnlyOwner() public {
        _setMaintainer(maintainer);
        // A hot key cannot rotate itself, add a peer, or touch ownership.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, maintainer));
        vm.prank(maintainer);
        reg.setMaintainer(repo, stranger);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, maintainer));
        vm.prank(maintainer);
        reg.transferRepoOwnership(repo, maintainer);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, stranger));
        vm.prank(stranger);
        reg.setMaintainer(repo, stranger);

        bytes32 missing = keccak256("missing");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        vm.prank(owner);
        reg.setMaintainer(missing, maintainer);
        assertEq(reg.roleEpoch(repo), 2);
    }

    function test_Transfer_StartKeepsRolesAndEpoch() public {
        _setMaintainer(maintainer);
        bytes32 before = _repoSnapshot(repo);
        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoOwnershipTransferStarted(repo, owner, heir);
        vm.prank(owner);
        reg.transferRepoOwnership(repo, heir);

        IModelRegistry.Repo memory r = reg.getRepo(repo);
        assertEq(r.owner, owner);
        assertEq(r.pendingOwner, heir);
        assertEq(r.maintainer, maintainer);
        assertEq(r.roleEpoch, 2);
        assertTrue(_repoSnapshot(repo) != before);
        // A pending owner has no power yet.
        assertFalse(reg.isRepoWriter(repo, heir));
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, heir));
        vm.prank(heir);
        reg.pushCommit(repo, bytes32(0), CID, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, heir));
        vm.prank(heir);
        reg.setMaintainer(repo, heir);
        // The current owner and maintainer keep working.
        _push(owner, repo, CID, URI);
        _push(maintainer, repo, CID2, URI);
    }

    function test_Transfer_CancelAndReplace() public {
        vm.prank(owner);
        reg.transferRepoOwnership(repo, heir);
        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoOwnershipTransferStarted(repo, owner, address(0));
        vm.prank(owner);
        reg.transferRepoOwnership(repo, address(0));
        assertEq(reg.getRepo(repo).pendingOwner, address(0));
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotPendingRepoOwner.selector, repo, heir));
        vm.prank(heir);
        reg.acceptRepoOwnership(repo);

        // Replacing the nominee shuts the first one out.
        vm.prank(owner);
        reg.transferRepoOwnership(repo, heir);
        vm.prank(owner);
        reg.transferRepoOwnership(repo, stranger);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotPendingRepoOwner.selector, repo, heir));
        vm.prank(heir);
        reg.acceptRepoOwnership(repo);
        vm.prank(stranger);
        reg.acceptRepoOwnership(repo);
        assertEq(reg.getRepo(repo).owner, stranger);
    }

    function test_Transfer_OnlyOwnerAndKnownRepo() public {
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, stranger));
        vm.prank(stranger);
        reg.transferRepoOwnership(repo, stranger);

        bytes32 missing = keccak256("missing");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        vm.prank(owner);
        reg.transferRepoOwnership(missing, heir);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        vm.prank(heir);
        reg.acceptRepoOwnership(missing);
    }

    function test_Accept_ClearsMaintainerAndBumpsEpoch() public {
        _setMaintainer(maintainer);
        vm.prank(owner);
        reg.transferRepoOwnership(repo, heir);

        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoOwnershipTransferred(repo, owner, heir);
        vm.expectEmit(true, true, true, true, address(reg));
        emit RepoMaintainerSet(repo, maintainer, address(0));
        vm.expectEmit(true, true, true, true, address(reg));
        emit RoleEpochBumped(repo, 3);
        vm.prank(heir);
        reg.acceptRepoOwnership(repo);

        IModelRegistry.Repo memory r = reg.getRepo(repo);
        assertEq(r.owner, heir);
        assertEq(r.pendingOwner, address(0));
        assertEq(r.maintainer, address(0));
        assertEq(r.roleEpoch, 3);

        // Neither the old cold key nor the old hot key keeps any power.
        assertFalse(reg.isRepoWriter(repo, owner));
        assertFalse(reg.isRepoWriter(repo, maintainer));
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, owner));
        vm.prank(owner);
        reg.pushCommit(repo, bytes32(0), CID, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, maintainer));
        vm.prank(maintainer);
        reg.pushCommit(repo, bytes32(0), CID, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, owner));
        vm.prank(owner);
        reg.setMaintainer(repo, maintainer);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, owner));
        vm.prank(owner);
        reg.transferRepoOwnership(repo, owner);
        // The acceptance cannot be replayed.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotPendingRepoOwner.selector, repo, heir));
        vm.prank(heir);
        reg.acceptRepoOwnership(repo);

        _push(heir, repo, CID, URI);
        vm.prank(heir);
        reg.setMaintainer(repo, stranger);
        assertEq(reg.roleEpoch(repo), 4);
    }

    function test_Accept_WithoutMaintainerEmitsNoMaintainerEvent() public {
        vm.prank(owner);
        reg.transferRepoOwnership(repo, heir);
        vm.recordLogs();
        vm.prank(heir);
        reg.acceptRepoOwnership(repo);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        assertEq(logs[0].topics[0], RepoOwnershipTransferred.selector);
        assertEq(logs[1].topics[0], RoleEpochBumped.selector);
        assertEq(reg.roleEpoch(repo), 2);
    }

    function test_Accept_RequiresPendingOwner() public {
        // Nothing pending: nobody, including the owner, can "accept".
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotPendingRepoOwner.selector, repo, stranger));
        vm.prank(stranger);
        reg.acceptRepoOwnership(repo);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotPendingRepoOwner.selector, repo, owner));
        vm.prank(owner);
        reg.acceptRepoOwnership(repo);

        vm.prank(owner);
        reg.transferRepoOwnership(repo, heir);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotPendingRepoOwner.selector, repo, stranger));
        vm.prank(stranger);
        reg.acceptRepoOwnership(repo);
        assertEq(reg.getRepo(repo).owner, owner);
    }

    function test_Transfer_ToSelfRevokesHotKey() public {
        _setMaintainer(maintainer);
        vm.startPrank(owner);
        reg.transferRepoOwnership(repo, owner);
        reg.acceptRepoOwnership(repo);
        vm.stopPrank();
        IModelRegistry.Repo memory r = reg.getRepo(repo);
        assertEq(r.owner, owner);
        assertEq(r.maintainer, address(0));
        assertEq(r.roleEpoch, 3);
    }

    function test_Roles_ArePerRepository() public {
        bytes32 other = _create(stranger, "other/repo", bytes32(0), IModelRegistry.ModelRelation.BASE);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, other, owner));
        vm.prank(owner);
        reg.setMaintainer(other, owner);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, other, owner));
        vm.prank(owner);
        reg.pushCommit(other, bytes32(0), CID, URI);
        _setMaintainer(maintainer);
        assertFalse(reg.isRepoWriter(other, maintainer));
        assertEq(reg.roleEpoch(other), 1);
    }

    function testFuzz_RoleEpoch_OnlyGrowsAndCountsRoleChanges(uint256 seed, uint8 steps) public {
        uint256 n = bound(steps, 1, 40);
        address currentOwner = owner;
        uint64 expected = 1;
        for (uint256 i = 0; i < n; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            address target = address(uint160(0x1000 + (r >> 8) % 4));
            uint64 before = reg.roleEpoch(repo);
            if (r % 3 == 0) {
                vm.prank(currentOwner);
                reg.setMaintainer(repo, (r >> 16) % 5 == 0 ? address(0) : target);
                ++expected;
            } else if (r % 3 == 1) {
                vm.prank(currentOwner);
                reg.transferRepoOwnership(repo, target);
            } else {
                address pending = reg.getRepo(repo).pendingOwner;
                if (pending != address(0)) {
                    vm.prank(pending);
                    reg.acceptRepoOwnership(repo);
                    currentOwner = pending;
                    ++expected;
                    assertEq(reg.getRepo(repo).maintainer, address(0));
                }
            }
            assertGe(reg.roleEpoch(repo), before);
            assertEq(reg.roleEpoch(repo), expected);
            assertEq(reg.getRepo(repo).owner, currentOwner);
            assertTrue(reg.isRepoWriter(repo, currentOwner));
        }
    }
}

// =============================================================================
// Commits
// =============================================================================

contract ModelRegistryCommitTest is RegistryFixture {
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

    address[] internal expectedAuthors;

    function test_Push_FirstCommit() public {
        bytes32 expected = ModelHubSpec.commitHash(block.chainid, address(reg), repo, bytes32(0), 0, CID, URI);
        assertEq(reg.computeCommitHash(repo, bytes32(0), CID, URI), expected);
        assertFalse(reg.commitExists(expected));

        vm.expectEmit(true, true, true, true, address(reg));
        emit CommitPushed(repo, expected, bytes32(0), owner, 0, uint64(vm.getBlockTimestamp()), CID, URI);
        vm.prank(owner);
        assertEq(reg.pushCommit(repo, bytes32(0), CID, URI), expected);

        IModelRegistry.Commit memory c = reg.getCommit(expected);
        assertEq(c.commitHash, expected);
        assertEq(c.parentHash, bytes32(0));
        assertEq(c.repoId, repo);
        assertEq(c.index, 0);
        assertEq(c.timestamp, vm.getBlockTimestamp());
        assertEq(c.author, owner);
        assertEq(c.manifestCID, CID);
        assertEq(c.changelogURI, URI);

        assertTrue(reg.commitExists(expected));
        assertEq(reg.repoOfCommit(expected), repo);
        assertEq(reg.headOf(repo), expected);
        assertEq(reg.commitCount(repo), 1);
        assertEq(reg.commitHashAt(repo, 0), expected);
        IModelRegistry.Repo memory r = reg.getRepo(repo);
        assertEq(r.headCommitHash, expected);
        assertEq(r.commitCount, 1);
        // A direct push does not consume a signature nonce.
        assertEq(reg.nonces(repo, owner), 0);
    }

    function test_Push_ChainsOnHead_OwnerAndMaintainer() public {
        _setMaintainer(maintainer);
        bytes32 c0 = _push(owner, repo, CID, URI);
        vm.warp(vm.getBlockTimestamp() + 3600);

        bytes32 expected = reg.computeCommitHash(repo, c0, CID2, "");
        vm.expectEmit(true, true, true, true, address(reg));
        emit CommitPushed(repo, expected, c0, maintainer, 1, uint64(vm.getBlockTimestamp()), CID2, "");
        vm.prank(maintainer);
        bytes32 c1 = reg.pushCommit(repo, c0, CID2, "");
        assertEq(c1, expected);

        IModelRegistry.Commit memory c = reg.getCommit(c1);
        assertEq(c.parentHash, c0);
        assertEq(c.index, 1);
        assertEq(c.author, maintainer);
        assertEq(c.timestamp, reg.getCommit(c0).timestamp + 3600);
        assertEq(c.changelogURI, "");
        assertEq(reg.headOf(repo), c1);
        assertEq(reg.commitHashAt(repo, 0), c0);
        assertEq(reg.commitHashAt(repo, 1), c1);
    }

    function test_Push_RevertUnknownRepo() public {
        bytes32 missing = keccak256("missing");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        vm.prank(owner);
        reg.pushCommit(missing, bytes32(0), CID, URI);
    }

    function test_Push_RevertNotWriter() public {
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, stranger));
        vm.prank(stranger);
        reg.pushCommit(repo, bytes32(0), CID, URI);
        // The writer check precedes content checks.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, stranger));
        vm.prank(stranger);
        reg.pushCommit(repo, keccak256("x"), "", URI);
        assertEq(reg.commitCount(repo), 0);
    }

    function test_Push_ManifestCIDBounds() public {
        vm.expectRevert(IModelRegistry.InvalidManifestCID.selector);
        vm.prank(owner);
        reg.pushCommit(repo, bytes32(0), "", URI);
        string memory tooLong = _str(129, 1);
        vm.expectRevert(IModelRegistry.InvalidManifestCID.selector);
        vm.prank(owner);
        reg.pushCommit(repo, bytes32(0), tooLong, URI);
        string memory huge = _str(20_000, 2);
        vm.expectRevert(IModelRegistry.InvalidManifestCID.selector);
        vm.prank(owner);
        reg.pushCommit(repo, bytes32(0), huge, URI);
        // The CID check precedes the changelog and parent checks.
        string memory longUri = _str(257, 3);
        vm.expectRevert(IModelRegistry.InvalidManifestCID.selector);
        vm.prank(owner);
        reg.pushCommit(repo, keccak256("x"), "", longUri);

        bytes32 a = _push(owner, repo, "Q", URI);
        string memory max = _str(128, 4);
        bytes32 b = _push(owner, repo, max, URI);
        assertEq(reg.getCommit(a).manifestCID, "Q");
        assertEq(reg.getCommit(b).manifestCID, max);
    }

    function test_Push_ChangelogURIBounds() public {
        string memory tooLong = _str(257, 1);
        vm.expectRevert(IModelRegistry.InvalidChangelogURI.selector);
        vm.prank(owner);
        reg.pushCommit(repo, bytes32(0), CID, tooLong);
        // ... and precedes the parent check.
        vm.expectRevert(IModelRegistry.InvalidChangelogURI.selector);
        vm.prank(owner);
        reg.pushCommit(repo, keccak256("x"), CID, tooLong);

        string memory max = _str(256, 2);
        bytes32 a = _push(owner, repo, CID, max);
        bytes32 b = _push(owner, repo, CID, "");
        assertEq(reg.getCommit(a).changelogURI, max);
        assertEq(reg.getCommit(b).changelogURI, "");
    }

    function test_Push_RevertParentMismatch() public {
        bytes32 bogus = keccak256("bogus");
        // A first commit must have the zero parent.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, bytes32(0), bogus));
        vm.prank(owner);
        reg.pushCommit(repo, bogus, CID, URI);

        bytes32 c0 = _push(owner, repo, CID, URI);
        // A second root is refused.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, c0, bytes32(0)));
        vm.prank(owner);
        reg.pushCommit(repo, bytes32(0), CID2, URI);

        bytes32 c1 = _push(owner, repo, CID2, URI);
        // Forking from an older commit (stale parent insertion) is refused.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, c1, c0));
        vm.prank(owner);
        reg.pushCommit(repo, c0, "fork", URI);
        // A commit cannot be its own parent's successor twice: re-pushing the head content on c0.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, c1, c0));
        vm.prank(owner);
        reg.pushCommit(repo, c0, CID2, URI);
        assertEq(reg.commitCount(repo), 2);
        assertEq(reg.headOf(repo), c1);
    }

    function test_Push_ParentFromAnotherRepoIsRefused() public {
        bytes32 other = _create(owner, "other/repo", bytes32(0), IModelRegistry.ModelRelation.BASE);
        bytes32 foreign = _push(owner, other, CID, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, bytes32(0), foreign));
        vm.prank(owner);
        reg.pushCommit(repo, foreign, CID, URI);
    }

    function test_Push_SameContentNeverRepeatsAHash() public {
        bytes32 other = _create(owner, "other/repo", bytes32(0), IModelRegistry.ModelRelation.BASE);
        bytes32 a0 = _push(owner, repo, CID, URI);
        bytes32 a1 = _push(owner, repo, CID, URI);
        bytes32 a2 = _push(owner, repo, CID, URI);
        bytes32 b0 = _push(owner, other, CID, URI);
        assertTrue(a0 != a1 && a1 != a2 && a0 != a2 && a0 != b0);
        assertEq(reg.repoOfCommit(a0), repo);
        assertEq(reg.repoOfCommit(b0), other);
        assertEq(reg.getCommit(b0).index, 0);
        assertEq(reg.getCommit(a2).index, 2);
        // Another registry instance and another chain give other hashes for the same push.
        ModelRegistry reg2 = new ModelRegistry();
        vm.prank(owner);
        reg2.createRepo(SLUG, bytes32(0), IModelRegistry.ModelRelation.BASE);
        vm.prank(owner);
        assertTrue(reg2.pushCommit(repo, bytes32(0), CID, URI) != a0);
        bytes32 here = reg.computeCommitHash(repo, a2, CID, URI);
        vm.chainId(block.chainid + 1);
        assertTrue(reg.computeCommitHash(repo, a2, CID, URI) != here);
    }

    function test_Commits_AreImmutable() public {
        _setMaintainer(maintainer);
        bytes32 c0 = _push(owner, repo, CID, URI);
        bytes32 c1 = _push(maintainer, repo, CID2, "v2");
        bytes32 s0 = _snapshot(c0);
        bytes32 s1 = _snapshot(c1);

        vm.warp(vm.getBlockTimestamp() + 30 days);
        _push(owner, repo, CID, URI);
        _setMaintainer(address(0));
        vm.prank(owner);
        reg.transferRepoOwnership(repo, stranger);
        vm.prank(stranger);
        reg.acceptRepoOwnership(repo);
        _push(stranger, repo, "rewrite-attempt", "v9");

        assertEq(_snapshot(c0), s0);
        assertEq(_snapshot(c1), s1);
        assertEq(reg.commitHashAt(repo, 0), c0);
        assertEq(reg.commitHashAt(repo, 1), c1);
        // History keeps the authors of the time, even though they hold no role any more.
        assertEq(reg.getCommit(c0).author, owner);
        assertEq(reg.getCommit(c1).author, maintainer);
        assertEq(reg.commitCount(repo), 4);
    }

    function test_GetCommit_RevertUnknown() public {
        bytes32 missing = keccak256("missing");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.CommitNotFound.selector, missing));
        reg.getCommit(missing);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.CommitNotFound.selector, bytes32(0)));
        reg.getCommit(bytes32(0));
        assertFalse(reg.commitExists(missing));
        assertFalse(reg.commitExists(bytes32(0)));
        assertEq(reg.repoOfCommit(missing), bytes32(0));
        // A repository id is not a commit hash.
        assertFalse(reg.commitExists(repo));
    }

    function testFuzz_Push_StringBounds(uint16 cidLen, uint16 uriLen) public {
        uint256 cl = bound(cidLen, 0, 400);
        uint256 ul = bound(uriLen, 0, 600);
        string memory cid = _str(cl, 11);
        string memory uri = _str(ul, 12);
        if (cl == 0 || cl > 128) {
            vm.expectRevert(IModelRegistry.InvalidManifestCID.selector);
        } else if (ul > 256) {
            vm.expectRevert(IModelRegistry.InvalidChangelogURI.selector);
        }
        vm.prank(owner);
        bytes32 h = reg.pushCommit(repo, bytes32(0), cid, uri);
        if (cl >= 1 && cl <= 128 && ul <= 256) {
            assertEq(reg.getCommit(h).manifestCID, cid);
            assertEq(reg.getCommit(h).changelogURI, uri);
            assertEq(ModelHubSpec.isValidManifestCID(cid) && ModelHubSpec.isValidChangelogURI(uri), true);
        } else {
            assertEq(reg.commitCount(repo), 0);
        }
    }

    function testFuzz_Push_WrongParentAlwaysRefused(bytes32 parent, uint8 depth) public {
        uint256 n = bound(depth, 0, 6);
        for (uint256 i = 0; i < n; ++i) {
            _push(owner, repo, CID, vm.toString(i));
        }
        bytes32 head = reg.headOf(repo);
        vm.assume(parent != head);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, head, parent));
        vm.prank(owner);
        reg.pushCommit(repo, parent, CID, URI);
    }

    /// @dev Random histories pushed by the owner, the maintainer, and both of them by signature.
    function testFuzz_History_IsLinearAndComplete(uint256 seed, uint8 length) public {
        uint256 n = bound(length, 1, 24);
        _setMaintainer(maintainer);
        bytes32 parent;
        for (uint256 i = 0; i < n; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            string memory cid = _str(1 + r % 128, r);
            string memory uri = _str((r >> 8) % 257, r >> 16);
            vm.warp(vm.getBlockTimestamp() + (r >> 32) % 1000);
            bytes32 expected = reg.computeCommitHash(repo, parent, cid, uri);
            assertFalse(reg.commitExists(expected));
            bytes32 got = _pushVia((r >> 64) % 4, parent, cid, uri);
            assertEq(got, expected);
            assertEq(reg.getCommit(got).manifestCID, cid);
            assertEq(reg.getCommit(got).changelogURI, uri);
            assertEq(reg.getCommit(got).timestamp, vm.getBlockTimestamp());
            parent = got;
        }

        assertEq(reg.commitCount(repo), n);
        assertEq(reg.headOf(repo), parent);
        bytes32 previous;
        uint64 lastTimestamp;
        for (uint256 i = 0; i < n; ++i) {
            IModelRegistry.Commit memory c = reg.getCommit(reg.commitHashAt(repo, i));
            assertEq(c.index, i);
            assertEq(c.parentHash, previous);
            assertEq(c.repoId, repo);
            assertEq(c.author, expectedAuthors[i]);
            assertGe(c.timestamp, lastTimestamp);
            assertEq(
                c.commitHash,
                ModelHubSpec.commitHash(
                    block.chainid, address(reg), repo, previous, uint64(i), c.manifestCID, c.changelogURI
                )
            );
            previous = c.commitHash;
            lastTimestamp = c.timestamp;
        }
        assertEq(previous, parent);
        assertEq(reg.nonces(repo, owner) + reg.nonces(repo, maintainer), signedPushes);
    }

    uint256 internal signedPushes;

    function _pushVia(uint256 mode, bytes32 parent, string memory cid, string memory uri) private returns (bytes32 h) {
        address author = mode % 2 == 0 ? owner : maintainer;
        expectedAuthors.push(author);
        if (mode < 2) {
            vm.prank(author);
            return reg.pushCommit(repo, parent, cid, uri);
        }
        ++signedPushes;
        uint256 deadline = _deadline();
        bytes memory sig = _sig(mode % 2 == 0 ? ownerKey : maintainerKey, repo, parent, cid, uri, author, deadline);
        return _relay(repo, parent, cid, uri, author, deadline, sig);
    }
}

// =============================================================================
// Signed pushes: EOA
// =============================================================================

contract ModelRegistrySigTest is RegistryFixture {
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

    function test_HashPushCommit_MatchesSpec() public {
        uint256 deadline = _deadline();
        bytes32 domain = ModelHubSpec.domainSeparator("ModelRegistry", "1", block.chainid, address(reg));
        bytes32 expected = _specDigest(domain, bytes32(0), CID, owner, 0, deadline, 1);
        assertEq(reg.hashPushCommit(repo, bytes32(0), CID, URI, owner, deadline), expected);

        // The digest follows the role epoch and the signer's nonce.
        _setMaintainer(maintainer);
        bytes32 afterEpoch = reg.hashPushCommit(repo, bytes32(0), CID, URI, owner, deadline);
        assertTrue(afterEpoch != expected);
        assertEq(afterEpoch, _specDigest(domain, bytes32(0), CID, owner, 0, deadline, 2));
        bytes32 c0 = _relay(repo, bytes32(0), CID, URI, owner, deadline, _signDigest(ownerKey, afterEpoch));
        assertEq(
            reg.hashPushCommit(repo, c0, CID, URI, owner, deadline), _specDigest(domain, c0, CID, owner, 1, deadline, 2)
        );
    }

    function test_BySig_OwnerEOA_RelayedByAnyone() public {
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        bytes32 expected = reg.computeCommitHash(repo, bytes32(0), CID, URI);

        vm.expectEmit(true, true, true, true, address(reg));
        emit CommitPushed(repo, expected, bytes32(0), owner, 0, uint64(vm.getBlockTimestamp()), CID, URI);
        assertEq(_relay(repo, bytes32(0), CID, URI, owner, deadline, sig), expected);

        IModelRegistry.Commit memory c = reg.getCommit(expected);
        assertEq(c.author, owner);
        assertEq(c.index, 0);
        assertEq(reg.nonces(repo, owner), 1);
        assertEq(reg.nonces(repo, relayer), 0);
        assertEq(reg.headOf(repo), expected);
        // The relayer gains nothing.
        assertFalse(reg.isRepoWriter(repo, relayer));
    }

    function test_BySig_MaintainerEOA_AndSelfRelay() public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);
        bytes32 c0 = _relay(repo, bytes32(0), CID, URI, maintainer, deadline, sig);
        assertEq(reg.getCommit(c0).author, maintainer);
        assertEq(reg.nonces(repo, maintainer), 1);
        assertEq(reg.nonces(repo, owner), 0);

        // The signer may also submit their own signature.
        sig = _sig(ownerKey, repo, c0, CID2, "", owner, deadline);
        vm.prank(owner);
        bytes32 c1 = reg.pushCommitBySig(repo, c0, CID2, "", owner, deadline, sig);
        assertEq(reg.getCommit(c1).author, owner);
        assertEq(reg.getCommit(c1).parentHash, c0);
    }

    function test_BySig_RevertUnknownRepoFirst() public {
        bytes32 missing = keccak256("missing");
        // Unknown repository is reported even when the deadline has also passed.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        reg.pushCommitBySig(missing, bytes32(0), CID, URI, owner, 0, "");
    }

    function test_BySig_DeadlineBoundary() public {
        uint256 deadline = vm.getBlockTimestamp() + 100;
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);

        vm.warp(deadline + 1);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.SignatureExpired.selector, deadline));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        // Expiry precedes the writer check.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.SignatureExpired.selector, deadline));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, stranger, deadline, sig);

        // Valid in the very second of the deadline.
        vm.warp(deadline);
        _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);
        assertEq(reg.commitCount(repo), 1);
    }

    function test_BySig_RevertSignerNotWriter() public {
        uint256 deadline = _deadline();
        // A perfectly valid signature of somebody with no role.
        bytes memory sig = _sig(strangerKey, repo, bytes32(0), CID, URI, stranger, deadline);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, stranger));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, stranger, deadline, sig);
        // The zero signer never matches the unset maintainer.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, address(0)));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, address(0), deadline, sig);
        // The writer check precedes content checks.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, stranger));
        reg.pushCommitBySig(repo, keccak256("x"), "", URI, stranger, deadline, sig);
    }

    function test_BySig_ContentChecksPrecedeSignature() public {
        uint256 deadline = _deadline();
        string memory longCid = _str(129, 1);
        string memory longUri = _str(257, 2);
        vm.expectRevert(IModelRegistry.InvalidManifestCID.selector);
        reg.pushCommitBySig(repo, bytes32(0), "", URI, owner, deadline, "");
        vm.expectRevert(IModelRegistry.InvalidManifestCID.selector);
        reg.pushCommitBySig(repo, bytes32(0), longCid, longUri, owner, deadline, "");
        vm.expectRevert(IModelRegistry.InvalidChangelogURI.selector);
        reg.pushCommitBySig(repo, keccak256("x"), CID, longUri, owner, deadline, "");
        bytes32 bogus = keccak256("x");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, bytes32(0), bogus));
        reg.pushCommitBySig(repo, bogus, CID, URI, owner, deadline, "");
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, "");
        assertEq(reg.nonces(repo, owner), 0);
    }

    /// @dev A relayer holding a valid signature cannot swap any signed field.
    function test_BySig_NoContentSubstitution() public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);

        _expectInvalidSig(repo, bytes32(0), CID2, URI, owner, deadline, sig);
        _expectInvalidSig(repo, bytes32(0), CID, "ipfs://evil", owner, deadline, sig);
        _expectInvalidSig(repo, bytes32(0), CID, "", owner, deadline, sig);
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline + 1, sig);
        // Attributing the owner's signature to the maintainer (another writer) fails too.
        _expectInvalidSig(repo, bytes32(0), CID, URI, maintainer, deadline, sig);
        // Swapping CID and URI contents around is not a collision.
        _expectInvalidSig(repo, bytes32(0), URI, CID, owner, deadline, sig);

        assertEq(reg.commitCount(repo), 0);
        assertEq(reg.nonces(repo, owner), 0);
        _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);
    }

    function test_BySig_ReplayIsRefused() public {
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        bytes32 c0 = _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);

        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, c0, bytes32(0)));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        // Re-aiming the old signature at the new head fails on the signature itself.
        _expectInvalidSig(repo, c0, CID, URI, owner, deadline, sig);
        assertEq(reg.commitCount(repo), 1);
        assertEq(reg.nonces(repo, owner), 1);
    }

    /// @dev The nonce is part of the signed struct: a signer can pre-sign a chain, and a
    ///      signature made for an earlier nonce is void once that nonce is spent.
    function test_BySig_NonceBinding() public {
        uint256 deadline = _deadline();
        bytes32 c0 = reg.computeCommitHash(repo, bytes32(0), CID, URI);
        bytes memory sig0 = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        bytes32 domain = reg.DOMAIN_SEPARATOR();
        bytes memory sig1 = _signDigest(ownerKey, _specDigest(domain, c0, CID2, owner, 1, deadline, 1));
        bytes memory staleNonce = _signDigest(ownerKey, _specDigest(domain, c0, CID2, owner, 0, deadline, 1));

        // The second link cannot go first.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, bytes32(0), c0));
        reg.pushCommitBySig(repo, c0, CID2, URI, owner, deadline, sig1);

        assertEq(_relay(repo, bytes32(0), CID, URI, owner, deadline, sig0), c0);
        _expectInvalidSig(repo, c0, CID2, URI, owner, deadline, staleNonce);
        bytes32 c1 = _relay(repo, c0, CID2, URI, owner, deadline, sig1);
        assertEq(reg.getCommit(c1).parentHash, c0);
        assertEq(reg.nonces(repo, owner), 2);
    }

    function test_BySig_NoncesArePerRepoAndPerSigner() public {
        bytes32 other = _create(owner, "other/repo", bytes32(0), IModelRegistry.ModelRelation.BASE);
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        _relay(repo, bytes32(0), CID, URI, owner, deadline, _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline));
        assertEq(reg.nonces(repo, owner), 1);
        assertEq(reg.nonces(other, owner), 0);
        assertEq(reg.nonces(repo, maintainer), 0);
        // A failed attempt spends nothing.
        _expectInvalidSig(other, bytes32(0), CID, URI, owner, deadline, hex"00");
        assertEq(reg.nonces(other, owner), 0);
    }

    function test_BySig_NoCrossRepoReplay() public {
        // Same owner, same (empty) head, same nonce and epoch in both repositories.
        bytes32 other = _create(owner, "other/repo", bytes32(0), IModelRegistry.ModelRelation.BASE);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        _expectInvalidSig(other, bytes32(0), CID, URI, owner, deadline, sig);
        _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);
        _expectInvalidSig(other, bytes32(0), CID, URI, owner, deadline, sig);
        assertEq(reg.commitCount(other), 0);
    }

    function test_BySig_NoCrossRegistryReplay() public {
        ModelRegistry reg2 = new ModelRegistry();
        vm.prank(owner);
        reg2.createRepo(SLUG, bytes32(0), IModelRegistry.ModelRelation.BASE);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        vm.expectRevert(IModelRegistry.InvalidSignature.selector);
        reg2.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);
    }

    function test_BySig_NoCrossChainReplay() public {
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        // Read through the cheatcode: with via-IR (coverage) `block.chainid` may be re-read after vm.chainId.
        uint256 home = vm.getChainId();
        vm.chainId(1);
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        vm.chainId(home);
        _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);
    }

    function test_BySig_SetMaintainerVoidsOutstandingSignatures() public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        bytes memory ownerSig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        bytes memory hotSig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);

        // Re-setting the same maintainer changes no role but revokes every signed push.
        _setMaintainer(maintainer);
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, ownerSig);
        _expectInvalidSig(repo, bytes32(0), CID, URI, maintainer, deadline, hotSig);

        // Fresh signatures for the new epoch work.
        hotSig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);
        _relay(repo, bytes32(0), CID, URI, maintainer, deadline, hotSig);
    }

    function test_BySig_RemovedMaintainerCannotUseOldSignature() public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        bytes memory hotSig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);

        _setMaintainer(stranger);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, maintainer));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, maintainer, deadline, hotSig);

        // Reinstated later: the role is back, the old signature is not.
        _setMaintainer(maintainer);
        assertTrue(reg.isRepoWriter(repo, maintainer));
        _expectInvalidSig(repo, bytes32(0), CID, URI, maintainer, deadline, hotSig);
        assertEq(reg.commitCount(repo), 0);
    }

    function test_BySig_OwnershipTransferVoidsSignatures() public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        bytes memory ownerSig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        bytes memory hotSig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);

        // Starting a transfer changes no role, so signatures stay valid until it is accepted.
        vm.prank(owner);
        reg.transferRepoOwnership(repo, stranger);
        assertEq(reg.hashPushCommit(repo, bytes32(0), CID, URI, owner, deadline) != bytes32(0), true);
        uint256 snap = vm.snapshotState();
        _relay(repo, bytes32(0), CID, URI, owner, deadline, ownerSig);
        vm.revertToState(snap);

        vm.prank(stranger);
        reg.acceptRepoOwnership(repo);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, owner));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, ownerSig);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, maintainer));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, maintainer, deadline, hotSig);

        // Ownership comes back to the first owner: same signer, nonce and head, but a later epoch.
        vm.prank(stranger);
        reg.transferRepoOwnership(repo, owner);
        vm.prank(owner);
        reg.acceptRepoOwnership(repo);
        assertEq(reg.nonces(repo, owner), 0);
        assertEq(reg.headOf(repo), bytes32(0));
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, ownerSig);
        assertEq(reg.commitCount(repo), 0);
    }

    function test_BySig_StaleParentAfterAnotherPush() public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        // The maintainer lands a commit first; the owner's signed root is now stale.
        bytes32 c0 = _push(maintainer, repo, CID2, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, c0, bytes32(0)));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        _expectInvalidSig(repo, c0, CID, URI, owner, deadline, sig);
        assertEq(reg.commitCount(repo), 1);
    }

    function test_BySig_RejectsMalformedAndMalleableSignatures() public {
        uint256 deadline = _deadline();
        bytes32 digest = reg.hashPushCommit(repo, bytes32(0), CID, URI, owner, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, digest);

        // High-s twin of a valid signature.
        bytes memory twin = abi.encodePacked(r, bytes32(SECP256K1_N - uint256(s)), v == 27 ? uint8(28) : uint8(27));
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, twin);
        // Wrong recovery id, EIP-2098 compact form, truncated, padded, empty.
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, abi.encodePacked(r, s, v == 27 ? uint8(28) : 27));
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, abi.encodePacked(r, s, uint8(v - 27)));
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, abi.encodePacked(r, s));
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, abi.encodePacked(r, s, v, uint8(0)));
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, "");
        // A signature over the raw struct hash, without the domain.
        bytes memory noDomain = _signDigest(ownerKey, _specStruct(bytes32(0), CID, owner, 0, deadline, 1));
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, noDomain);
        // A wrong domain (other name).
        bytes memory wrongDomain = _signDigest(
            ownerKey,
            _specDigest(
                ModelHubSpec.domainSeparator("SecurityStaking", "1", block.chainid, address(reg)),
                bytes32(0),
                CID,
                owner,
                0,
                deadline,
                1
            )
        );
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, wrongDomain);

        _relay(repo, bytes32(0), CID, URI, owner, deadline, abi.encodePacked(r, s, v));
    }

    function testFuzz_BySig_RandomBytesRejected(bytes memory sig) public {
        uint256 deadline = _deadline();
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        assertEq(reg.nonces(repo, owner), 0);
    }

    function testFuzz_BySig_WrongKeyRejected(uint256 key) public {
        key = bound(key, 1, SECP256K1_N - 1);
        vm.assume(key != ownerKey);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(key, repo, bytes32(0), CID, URI, owner, deadline);
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, sig);
    }

    function testFuzz_BySig_Deadline(uint32 nowTs, uint32 deadline) public {
        vm.warp(uint256(nowTs) + 1);
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        if (uint256(nowTs) + 1 > deadline) {
            vm.expectRevert(abi.encodeWithSelector(IModelRegistry.SignatureExpired.selector, uint256(deadline)));
            reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        } else {
            _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);
            assertEq(reg.commitCount(repo), 1);
        }
    }

    /// @dev Sign one push, then present it with exactly one field changed.
    function testFuzz_BySig_AnySingleFieldChangeRejected(uint8 field, uint256 salt) public {
        _setMaintainer(maintainer);
        bytes32 other = _create(owner, "other/repo", bytes32(0), IModelRegistry.ModelRelation.BASE);
        vm.prank(owner);
        reg.setMaintainer(other, maintainer);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);

        field = uint8(bound(field, 0, 5));
        string memory cid = CID;
        string memory uri = URI;
        bytes32 repoId = repo;
        address signer = owner;
        uint256 dl = deadline;
        if (field == 0) {
            cid = _str(1 + salt % 128, salt);
            vm.assume(keccak256(bytes(cid)) != keccak256(bytes(CID)));
        } else if (field == 1) {
            uri = _str(salt % 257, salt);
            vm.assume(keccak256(bytes(uri)) != keccak256(bytes(URI)));
        } else if (field == 2) {
            repoId = other;
        } else if (field == 3) {
            signer = maintainer;
        } else if (field == 4) {
            dl = bound(salt, vm.getBlockTimestamp(), type(uint256).max);
            vm.assume(dl != deadline);
        } else {
            // Flip one bit of the signature itself.
            sig[salt % 64] = bytes1(uint8(sig[salt % 64]) ^ uint8(1 << (salt % 8)));
        }
        _expectInvalidSig(repoId, bytes32(0), cid, uri, signer, dl, sig);
        assertEq(reg.commitCount(repo) + reg.commitCount(other), 0);
    }

    /// @dev Whatever role change happens between signing and relaying, the signature is dead.
    function testFuzz_BySig_AnyRoleChangeInvalidates(uint8 change, bool hot) public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        address signer = hot ? maintainer : owner;
        bytes memory sig = _sig(hot ? maintainerKey : ownerKey, repo, bytes32(0), CID, URI, signer, deadline);

        change = uint8(bound(change, 0, 3));
        if (change == 0) {
            _setMaintainer(maintainer);
        } else if (change == 1) {
            _setMaintainer(address(0));
        } else if (change == 2) {
            _setMaintainer(stranger);
        } else {
            vm.prank(owner);
            reg.transferRepoOwnership(repo, stranger);
            vm.prank(stranger);
            reg.acceptRepoOwnership(repo);
        }
        if (reg.isRepoWriter(repo, signer)) {
            _expectInvalidSig(repo, bytes32(0), CID, URI, signer, deadline, sig);
        } else {
            vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, signer));
            reg.pushCommitBySig(repo, bytes32(0), CID, URI, signer, deadline, sig);
        }
        assertEq(reg.commitCount(repo), 0);
        assertEq(reg.nonces(repo, signer), 0);
    }
}

// =============================================================================
// Signed pushes: ERC-1271 smart wallets
// =============================================================================

contract ModelRegistryERC1271Test is RegistryFixture {
    MockERC1271Wallet internal wallet;
    bytes32 internal walletRepo;
    uint256 internal walletKey;
    address internal walletSigner;

    function setUp() public override {
        super.setUp();
        (walletSigner, walletKey) = makeAddrAndKey("walletSigner");
        wallet = new MockERC1271Wallet(walletSigner);
        // The wallet creates its own repository through `execute`.
        vm.prank(walletSigner);
        bytes memory ret = wallet.execute(
            address(reg),
            abi.encodeCall(IModelRegistry.createRepo, ("wallet/model", bytes32(0), IModelRegistry.ModelRelation.BASE))
        );
        walletRepo = abi.decode(ret, (bytes32));
    }

    function test_Wallet_OwnsRepoAndPushesBySig() public {
        assertEq(reg.getRepo(walletRepo).owner, address(wallet));
        uint256 deadline = _deadline();
        bytes memory sig = _sig(walletKey, walletRepo, bytes32(0), CID, URI, address(wallet), deadline);
        bytes32 c0 = _relay(walletRepo, bytes32(0), CID, URI, address(wallet), deadline, sig);
        assertEq(reg.getCommit(c0).author, address(wallet));
        assertEq(reg.nonces(walletRepo, address(wallet)), 1);
        // The key behind the wallet holds no role of its own.
        assertFalse(reg.isRepoWriter(walletRepo, walletSigner));
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, walletRepo, walletSigner));
        reg.pushCommitBySig(walletRepo, c0, CID, URI, walletSigner, deadline, sig);
    }

    function test_Wallet_AsMaintainer() public {
        _setMaintainer(address(wallet));
        uint256 deadline = _deadline();
        bytes memory sig = _sig(walletKey, repo, bytes32(0), CID, URI, address(wallet), deadline);
        bytes32 c0 = _relay(repo, bytes32(0), CID, URI, address(wallet), deadline, sig);
        assertEq(reg.getCommit(c0).author, address(wallet));

        // Rotated out by the cold owner: the wallet's next signature is refused.
        sig = _sig(walletKey, repo, c0, CID2, URI, address(wallet), deadline);
        _setMaintainer(maintainer);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, address(wallet)));
        reg.pushCommitBySig(repo, c0, CID2, URI, address(wallet), deadline, sig);
    }

    function test_Wallet_WrongKeyAndSubstitutionRejected() public {
        uint256 deadline = _deadline();
        bytes memory wrong = _sig(strangerKey, walletRepo, bytes32(0), CID, URI, address(wallet), deadline);
        _expectInvalidSig(walletRepo, bytes32(0), CID, URI, address(wallet), deadline, wrong);
        bytes memory sig = _sig(walletKey, walletRepo, bytes32(0), CID, URI, address(wallet), deadline);
        _expectInvalidSig(walletRepo, bytes32(0), CID2, URI, address(wallet), deadline, sig);
        _expectInvalidSig(walletRepo, bytes32(0), CID, URI, address(wallet), deadline, "");
        assertEq(reg.commitCount(walletRepo), 0);
    }

    /// @dev The wallet moves to another key (the path to a post-quantum scheme): signatures of
    ///      the old key die at once, with no registry transaction, and the address keeps its role.
    function test_Wallet_SignerRotationRevokesOldSignatures() public {
        uint256 deadline = _deadline();
        bytes memory oldSig = _sig(walletKey, walletRepo, bytes32(0), CID, URI, address(wallet), deadline);
        (address next, uint256 nextKey) = makeAddrAndKey("nextSigner");
        vm.prank(walletSigner);
        wallet.rotateSigner(next);

        _expectInvalidSig(walletRepo, bytes32(0), CID, URI, address(wallet), deadline, oldSig);
        assertEq(reg.roleEpoch(walletRepo), 1);
        bytes memory newSig = _sig(nextKey, walletRepo, bytes32(0), CID, URI, address(wallet), deadline);
        _relay(walletRepo, bytes32(0), CID, URI, address(wallet), deadline, newSig);
        assertEq(reg.getRepo(walletRepo).owner, address(wallet));
    }

    function test_Wallet_TwoStepTransferToWallet() public {
        vm.prank(owner);
        reg.transferRepoOwnership(repo, address(wallet));
        vm.prank(walletSigner);
        wallet.execute(address(reg), abi.encodeCall(IModelRegistry.acceptRepoOwnership, (repo)));
        assertEq(reg.getRepo(repo).owner, address(wallet));
        uint256 deadline = _deadline();
        bytes memory sig = _sig(walletKey, repo, bytes32(0), CID, URI, address(wallet), deadline);
        _relay(repo, bytes32(0), CID, URI, address(wallet), deadline, sig);
    }

    function test_ScriptedWallet_EveryBadAnswerIsInvalid() public {
        ScriptedWallet w = new ScriptedWallet();
        bytes32 id = _create(address(w), "scripted/model", bytes32(0), IModelRegistry.ModelRelation.BASE);
        uint256 deadline = _deadline();

        for (uint8 m = 1; m <= 4; ++m) {
            w.setMode(ScriptedWallet.Mode(m));
            _expectInvalidSig(id, bytes32(0), CID, URI, address(w), deadline, hex"1234");
        }
        assertEq(reg.commitCount(id), 0);
        assertEq(reg.nonces(id, address(w)), 0);

        // Nothing assumes a 65-byte signature: a wallet may accept any scheme and any length.
        w.setMode(ScriptedWallet.Mode.ACCEPT);
        bytes memory pqSignature = bytes(_str(2420, 7));
        bytes32 c0 = _relay(id, bytes32(0), CID, URI, address(w), deadline, pqSignature);
        assertEq(reg.getCommit(c0).author, address(w));
        _relay(id, c0, CID2, URI, address(w), deadline, "");
        assertEq(reg.nonces(id, address(w)), 2);
    }

    /// @dev A contract writer that does not implement ERC-1271 at all can push directly but can
    ///      never be signed for.
    function test_ContractWithoutERC1271CannotSign() public {
        address plain = address(new PlainOwner(reg));
        bytes32 id = PlainOwner(plain).create("plain/model");
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, id, bytes32(0), CID, URI, plain, deadline);
        _expectInvalidSig(id, bytes32(0), CID, URI, plain, deadline, sig);
        bytes32 c0 = PlainOwner(plain).push(id, bytes32(0), CID, URI);
        assertEq(reg.getCommit(c0).author, plain);
    }

    /// @dev The wallet tries to change the repository's maintainer from inside the signature
    ///      check. The check is a STATICCALL, so the callback cannot write.
    function test_ReentrantWallet_CallbackCannotChangeRoles() public {
        ReentrantWallet w = new ReentrantWallet(address(reg));
        bytes32 id = _create(address(w), "reentrant/model", bytes32(0), IModelRegistry.ModelRelation.BASE);
        uint256 deadline = _deadline();
        bytes memory payload = abi.encodeCall(IModelRegistry.setMaintainer, (id, stranger));

        // Failure bubbled: the push is refused and nothing moved.
        w.arm(payload, false);
        _expectInvalidSig(id, bytes32(0), CID, URI, address(w), deadline, "");
        assertEq(reg.getRepo(id).maintainer, address(0));
        assertEq(reg.roleEpoch(id), 1);
        assertEq(reg.nonces(id, address(w)), 0);

        // Failure swallowed: the push lands exactly once and the callback left no trace.
        w.arm(payload, true);
        bytes32 c0 = _relay(id, bytes32(0), CID, URI, address(w), deadline, "");
        assertEq(reg.commitCount(id), 1);
        assertEq(reg.headOf(id), c0);
        assertEq(reg.getRepo(id).maintainer, address(0));
        assertEq(reg.roleEpoch(id), 1);
        assertEq(reg.nonces(id, address(w)), 1);

        // The very same payload does work from an ordinary call, so the test above is not vacuous.
        assertTrue(w.fire());
        assertEq(reg.getRepo(id).maintainer, stranger);
        assertEq(reg.roleEpoch(id), 2);
    }

    /// @dev The wallet tries to push (directly and by signature) from inside the signature check.
    function test_ReentrantWallet_CallbackCannotPush() public {
        ReentrantWallet w = new ReentrantWallet(address(reg));
        bytes32 id = _create(address(w), "reentrant/model", bytes32(0), IModelRegistry.ModelRelation.BASE);
        uint256 deadline = _deadline();

        // Direct nested push of other content on the same parent.
        w.arm(abi.encodeCall(IModelRegistry.pushCommit, (id, bytes32(0), "nested", "")), true);
        bytes32 c0 = _relay(id, bytes32(0), CID, URI, address(w), deadline, "");
        assertEq(reg.commitCount(id), 1);
        assertEq(reg.getCommit(c0).manifestCID, CID);
        assertFalse(reg.commitExists(reg.computeCommitHash(id, bytes32(0), "nested", "")));

        // Nested signed push of the same message (a self-replay inside the check).
        w.arm(abi.encodeCall(IModelRegistry.pushCommitBySig, (id, c0, CID2, URI, address(w), deadline, "")), true);
        bytes32 c1 = _relay(id, c0, CID2, URI, address(w), deadline, "");
        assertEq(reg.commitCount(id), 2);
        assertEq(reg.headOf(id), c1);
        assertEq(reg.nonces(id, address(w)), 2);
        assertEq(reg.getCommit(c1).parentHash, c0);

        // With the failure bubbled the outer push is refused as well.
        w.arm(abi.encodeCall(IModelRegistry.pushCommit, (id, c1, "nested", "")), false);
        _expectInvalidSig(id, c1, CID, URI, address(w), deadline, "");
        assertEq(reg.commitCount(id), 2);
    }

    /// @dev What a wallet can read during the check is the state before the push.
    function test_ObservingWallet_SeesPreStateAndCanRevoke() public {
        ObservingWallet w = new ObservingWallet(reg);
        bytes32 id = _create(address(w), "observing/model", bytes32(0), IModelRegistry.ModelRelation.BASE);
        uint256 deadline = _deadline();

        bytes32 digest = reg.hashPushCommit(id, bytes32(0), CID, URI, address(w), deadline);
        // Expecting post-state (count 1) is wrong: the check runs before any write.
        w.expect(id, bytes32(0), 0, 1);
        _expectInvalidSig(id, bytes32(0), CID, URI, address(w), deadline, abi.encode(digest));
        w.expect(id, bytes32(0), 0, 0);
        // The wallet is shown exactly the digest hashPushCommit reports.
        _expectInvalidSig(id, bytes32(0), CID, URI, address(w), deadline, abi.encode(keccak256("other")));
        bytes32 c0 = _relay(id, bytes32(0), CID, URI, address(w), deadline, abi.encode(digest));

        // Wallet-side revocation between "signing" and relaying.
        digest = reg.hashPushCommit(id, c0, CID2, URI, address(w), deadline);
        w.expect(id, c0, 1, 1);
        w.revoke();
        _expectInvalidSig(id, c0, CID2, URI, address(w), deadline, abi.encode(digest));
        assertEq(reg.commitCount(id), 1);
        assertEq(reg.nonces(id, address(w)), 1);
    }

    function testFuzz_Wallet_OnlyCurrentSignerKeyWorks(uint256 key, bool rotate) public {
        key = bound(key, 1, SECP256K1_N - 1);
        address signerOfKey = vm.addr(key);
        if (rotate) {
            vm.prank(walletSigner);
            wallet.rotateSigner(signerOfKey);
        }
        uint256 deadline = _deadline();
        bytes memory sig = _sig(key, walletRepo, bytes32(0), CID, URI, address(wallet), deadline);
        if (wallet.signer() == signerOfKey) {
            _relay(walletRepo, bytes32(0), CID, URI, address(wallet), deadline, sig);
            assertEq(reg.commitCount(walletRepo), 1);
        } else {
            _expectInvalidSig(walletRepo, bytes32(0), CID, URI, address(wallet), deadline, sig);
        }
    }
}

/// @dev A contract account with no ERC-1271 support.
contract PlainOwner {
    IModelRegistry internal immutable REG;

    constructor(IModelRegistry reg_) {
        REG = reg_;
    }

    function create(string calldata slug) external returns (bytes32) {
        return REG.createRepo(slug, bytes32(0), IModelRegistry.ModelRelation.BASE);
    }

    function push(bytes32 repoId, bytes32 parent, string calldata cid, string calldata uri) external returns (bytes32) {
        return REG.pushCommit(repoId, parent, cid, uri);
    }
}
