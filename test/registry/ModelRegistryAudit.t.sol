// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {ModelRegistry} from "../../src/ModelRegistry.sol";
import {IModelRegistry} from "../../src/interfaces/IModelRegistry.sol";
import {ModelHubSpec} from "../../src/interfaces/ModelHubSpec.sol";
import {MockERC1271Wallet} from "../mocks/MockERC1271Wallet.sol";
import {ScriptedWallet, ReentrantWallet} from "./RegistryWallets.sol";
import {RegistryFixture} from "./ModelRegistry.t.sol";

/// @notice Regression and characterisation tests of the adversarial review recorded in
///         docs/audit/registry.md. Test names carry the finding id (REG-nn) they belong to.
contract ModelRegistryAuditTest is RegistryFixture {
    IModelRegistry.ModelRelation internal constant BASE = IModelRegistry.ModelRelation.BASE;
    IModelRegistry.ModelRelation internal constant FINETUNE = IModelRegistry.ModelRelation.FINETUNE;

    // ------------------------------------------------------------------ REG-01
    // A signer could not withdraw an outstanding signed push without the cold key or a commit.

    /// @dev Exploit shape: a signature with a far deadline stays executable for as long as the
    ///      head, the signer's nonce and the role epoch stand still. Fix: `invalidateNonce`.
    function test_REG01_SignerRevokesOutstandingPushWithoutColdKeyOrCommit() public {
        _setMaintainer(maintainer);
        uint256 deadline = type(uint256).max;
        bytes memory sig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);
        uint64 epoch = reg.roleEpoch(repo);

        // The exposure: ten years on, a relayer that kept (or stole) the signature still lands it.
        uint256 snap = vm.snapshotState();
        vm.warp(vm.getBlockTimestamp() + 3650 days);
        bytes32 stale = _relay(repo, bytes32(0), CID, URI, maintainer, deadline, sig);
        assertEq(reg.headOf(repo), stale);
        vm.revertToState(snap);
        assertEq(reg.commitCount(repo), 0);

        // The repair: the hot key withdraws it alone, without a commit and without the owner.
        vm.expectEmit(true, true, false, true, address(reg));
        emit IModelRegistry.NonceInvalidated(repo, maintainer, 1);
        vm.prank(maintainer);
        uint256 newNonce = reg.invalidateNonce(repo);
        assertEq(newNonce, 1);
        assertEq(reg.nonces(repo, maintainer), 1);
        assertEq(reg.roleEpoch(repo), epoch, "no role change");
        assertEq(reg.commitCount(repo), 0, "no commit");
        assertEq(reg.headOf(repo), bytes32(0));

        _expectInvalidSig(repo, bytes32(0), CID, URI, maintainer, deadline, sig);
        vm.warp(vm.getBlockTimestamp() + 3650 days);
        _expectInvalidSig(repo, bytes32(0), CID, URI, maintainer, deadline, sig);

        // The maintainer is still a writer and a fresh signature works.
        assertTrue(reg.isRepoWriter(repo, maintainer));
        bytes memory fresh = _sig(maintainerKey, repo, bytes32(0), CID2, URI, maintainer, deadline);
        bytes32 h = _relay(repo, bytes32(0), CID2, URI, maintainer, deadline, fresh);
        assertEq(reg.getCommit(h).author, maintainer);
        assertEq(reg.nonces(repo, maintainer), 2);
    }

    /// @dev Nonce griefing: invalidation reaches the caller's own nonce on that repository only.
    function test_REG01_InvalidateNonce_IsPerCallerAndPerRepo() public {
        _setMaintainer(maintainer);
        bytes32 other = _create(owner, "org/other", bytes32(0), BASE);
        vm.prank(owner);
        reg.setMaintainer(other, maintainer);

        uint256 deadline = _deadline();
        bytes memory sig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);
        bytes32 before = _repoSnapshot(repo);

        vm.prank(stranger);
        reg.invalidateNonce(repo);
        vm.prank(owner);
        reg.invalidateNonce(repo);
        vm.prank(maintainer);
        reg.invalidateNonce(other);

        assertEq(reg.nonces(repo, maintainer), 0);
        assertEq(reg.nonces(repo, stranger), 1);
        assertEq(reg.nonces(repo, owner), 1);
        assertEq(reg.nonces(other, maintainer), 1);
        assertEq(_repoSnapshot(repo), before, "invalidation writes nothing but a nonce");
        assertFalse(reg.isRepoWriter(repo, stranger), "invalidation grants no role");

        bytes32 h = _relay(repo, bytes32(0), CID, URI, maintainer, deadline, sig);
        assertEq(reg.getCommit(h).author, maintainer);
    }

    function test_REG01_InvalidateNonce_RevertUnknownRepo() public {
        bytes32 unknown = keccak256("nope");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, unknown));
        vm.prank(maintainer);
        reg.invalidateNonce(unknown);
    }

    /// @dev A smart wallet reaches the same switch through its own `execute`.
    function test_REG01_WalletInvalidatesThroughExecute() public {
        (address k, uint256 kk) = makeAddrAndKey("walletKey");
        MockERC1271Wallet wallet = new MockERC1271Wallet(k);
        _setMaintainer(address(wallet));
        uint256 deadline = _deadline();
        bytes memory sig = _sig(kk, repo, bytes32(0), CID, URI, address(wallet), deadline);

        vm.prank(k);
        wallet.execute(address(reg), abi.encodeCall(ModelRegistry.invalidateNonce, (repo)));
        assertEq(reg.nonces(repo, address(wallet)), 1);
        _expectInvalidSig(repo, bytes32(0), CID, URI, address(wallet), deadline, sig);
    }

    /// @dev The new entry point is no reentrancy lever: inside the ERC-1271 STATICCALL it fails.
    function test_REG01_InvalidateNonce_UnreachableFromSignatureCheck() public {
        ReentrantWallet w = new ReentrantWallet(address(reg));
        _setMaintainer(address(w));
        w.arm(abi.encodeCall(ModelRegistry.invalidateNonce, (repo)), false);

        // The callback failed inside the static context, the wallet bubbled it, the push fails.
        _expectInvalidSig(repo, bytes32(0), CID, URI, address(w), _deadline(), hex"");
        assertEq(reg.nonces(repo, address(w)), 0);

        // A wallet that swallows the failure approves; the nonce moved once, for the push only.
        w.arm(abi.encodeCall(ModelRegistry.invalidateNonce, (repo)), true);
        bytes32 h = _relay(repo, bytes32(0), CID, URI, address(w), _deadline(), hex"");
        assertEq(reg.headOf(repo), h);
        assertEq(reg.nonces(repo, address(w)), 1);

        // Outside the check the same payload is a perfectly valid call.
        assertTrue(w.fire());
        assertEq(reg.nonces(repo, address(w)), 2);
    }

    // ------------------------------------------------------------------ REG-02
    // Nonce griefing by third parties (not exploitable; kept as a regression).

    function testFuzz_REG02_ThirdPartiesNeverMoveASignersNonce(uint256 seed, uint8 steps) public {
        _setMaintainer(maintainer);
        uint256 n = bound(steps, 1, 24);
        uint256 deadline = _deadline();
        for (uint256 i = 0; i < n; ++i) {
            uint256 act = uint256(keccak256(abi.encode(seed, i))) % 5;
            bytes32 head = reg.headOf(repo);
            if (act == 0) {
                // Garbage signature in the maintainer's name.
                vm.prank(stranger);
                try reg.pushCommitBySig(repo, head, CID, URI, maintainer, deadline, abi.encode(seed, i)) {
                    fail();
                } catch {}
            } else if (act == 1) {
                // A stranger's own valid-looking signature in the maintainer's name.
                bytes memory sig = _sig(strangerKey, repo, head, CID, URI, maintainer, deadline);
                vm.prank(stranger);
                try reg.pushCommitBySig(repo, head, CID, URI, maintainer, deadline, sig) {
                    fail();
                } catch {}
            } else if (act == 2) {
                vm.prank(stranger);
                reg.invalidateNonce(repo);
            } else if (act == 3) {
                // Direct pushes (by either writer) do not consume signed-push nonces.
                _push(i % 2 == 0 ? owner : maintainer, repo, CID2, URI);
            } else {
                // The owner's signed pushes move the owner's nonce only.
                bytes memory sig = _sig(ownerKey, repo, head, CID, "", owner, deadline);
                _relay(repo, head, CID, "", owner, deadline, sig);
            }
            assertEq(reg.nonces(repo, maintainer), 0);
        }
        // Whatever happened, a signature on the current head with nonce 0 still lands.
        bytes32 tip = reg.headOf(repo);
        bytes memory good = _sig(maintainerKey, repo, tip, CID, URI, maintainer, deadline);
        bytes32 h = _relay(repo, tip, CID, URI, maintainer, deadline, good);
        assertEq(reg.getCommit(h).author, maintainer);
        assertEq(reg.nonces(repo, maintainer), 1);
    }

    // ------------------------------------------------------------------ REG-03
    // ERC-1271 replay between two wallets that share one key.

    function test_REG03_SameKeyTwoWallets_SignatureIsBoundToTheSignerAddress() public {
        (address k, uint256 kk) = makeAddrAndKey("sharedKey");
        MockERC1271Wallet a = new MockERC1271Wallet(k);
        MockERC1271Wallet b = new MockERC1271Wallet(k);

        // b owns a repository and a is its maintainer: both are writers in the same epoch.
        vm.startPrank(k);
        bytes32 id = abi.decode(
            b.execute(address(reg), abi.encodeCall(IModelRegistry.createRepo, ("shared/model", bytes32(0), BASE))),
            (bytes32)
        );
        b.execute(address(reg), abi.encodeCall(IModelRegistry.setMaintainer, (id, address(a))));
        vm.stopPrank();
        assertTrue(reg.isRepoWriter(id, address(a)));
        assertTrue(reg.isRepoWriter(id, address(b)));

        uint256 deadline = _deadline();
        bytes memory sigForA = _sig(kk, id, bytes32(0), CID, URI, address(a), deadline);

        // The key is b's key too, and b is a writer, yet a's signature does not speak for b.
        _expectInvalidSig(id, bytes32(0), CID, URI, address(b), deadline, sigForA);
        bytes32 h = _relay(id, bytes32(0), CID, URI, address(a), deadline, sigForA);
        assertEq(reg.getCommit(h).author, address(a));
        assertEq(reg.nonces(id, address(b)), 0);
    }

    // ------------------------------------------------------------------ REG-04
    // A role-holding EOA that gains code (EIP-7702 delegation on Sepolia).

    function test_REG04_AccountWithCodeIsJudgedByItsCode() public {
        _setMaintainer(maintainer);
        uint256 deadline = _deadline();
        bytes memory sig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);

        // Code that does not implement ERC-1271: the ECDSA signature stops counting (fail closed).
        vm.etch(maintainer, hex"00");
        _expectInvalidSig(repo, bytes32(0), CID, URI, maintainer, deadline, sig);
        // The account can still push directly.
        vm.prank(maintainer);
        bytes32 h0 = reg.pushCommit(repo, bytes32(0), CID2, URI);

        // Code that approves everything: the account has handed its role to whoever calls. This is
        // trust in the wallet code, which the registry cannot check.
        vm.etch(maintainer, address(new ScriptedWallet()).code);
        bytes32 h1 = _relay(repo, h0, CID, URI, maintainer, deadline, hex"deadbeef");
        assertEq(reg.getCommit(h1).author, maintainer);

        // Back to a plain EOA: ordinary ECDSA again.
        vm.etch(maintainer, hex"");
        bytes memory sig2 = _sig(maintainerKey, repo, h1, CID, URI, maintainer, deadline);
        _expectInvalidSig(repo, h1, CID, URI, maintainer, deadline, hex"deadbeef");
        _relay(repo, h1, CID, URI, maintainer, deadline, sig2);
    }

    // ------------------------------------------------------------------ REG-05
    // Front-running a relayed signed push.

    function test_REG05_FrontRunLandsTheSameCommitAndOnlyThat() public {
        uint256 deadline = _deadline();
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);
        bytes32 expected = reg.computeCommitHash(repo, bytes32(0), CID, URI);

        // The front-runner copies the pending transaction: it can only land what was signed.
        vm.prank(stranger);
        bytes32 h = reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        assertEq(h, expected);
        assertEq(reg.getCommit(h).author, owner);
        assertFalse(reg.isRepoWriter(repo, stranger));

        // The relayer's identical transaction now reverts (stale parent); a batching relayer must
        // tolerate that, the registry cannot.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, h, bytes32(0)));
        vm.prank(relayer);
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);
        // And the signature cannot be stacked on the new head either.
        _expectInvalidSig(repo, h, CID, URI, owner, deadline, sig);
        assertEq(reg.commitCount(repo), 1);
    }

    // ------------------------------------------------------------------ REG-06
    // Parent races and pre-signed chains.

    function test_REG06_PreSignedChainExecutesOnlyInOrder() public {
        uint256 deadline = _deadline();
        bytes32 domain = reg.DOMAIN_SEPARATOR();
        bytes32 h1 = ModelHubSpec.commitHash(vm.getChainId(), address(reg), repo, bytes32(0), 0, CID, URI);
        bytes32 h2 = ModelHubSpec.commitHash(vm.getChainId(), address(reg), repo, h1, 1, CID2, URI);

        bytes memory sig1 = _signDigest(ownerKey, _specDigest(domain, bytes32(0), CID, owner, 0, deadline, 1));
        bytes memory sig2 = _signDigest(ownerKey, _specDigest(domain, h1, CID2, owner, 1, deadline, 1));

        // Second first: its parent is not the head.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, bytes32(0), h1));
        reg.pushCommitBySig(repo, h1, CID2, URI, owner, deadline, sig2);
        // Second signature on the first parent: wrong nonce and wrong content.
        _expectInvalidSig(repo, bytes32(0), CID2, URI, owner, deadline, sig2);

        assertEq(_relay(repo, bytes32(0), CID, URI, owner, deadline, sig1), h1);
        assertEq(_relay(repo, h1, CID2, URI, owner, deadline, sig2), h2);
        assertEq(reg.commitHashAt(repo, 0), h1);
        assertEq(reg.commitHashAt(repo, 1), h2);

        // Neither can be used again, on any parent.
        _expectInvalidSig(repo, h2, CID, URI, owner, deadline, sig1);
        _expectInvalidSig(repo, h2, CID2, URI, owner, deadline, sig2);
    }

    function test_REG06_OwnerAndMaintainerRace_ExactlyOneWins() public {
        _setMaintainer(maintainer);
        bytes32 h0 = _push(owner, repo, CID, URI);

        // Both build on h0; the maintainer's transaction is mined first.
        vm.prank(maintainer);
        bytes32 hm = reg.pushCommit(repo, h0, CID2, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, repo, hm, h0));
        vm.prank(owner);
        reg.pushCommit(repo, h0, CID, "");

        assertEq(reg.commitCount(repo), 2);
        assertEq(reg.getCommit(hm).parentHash, h0);
        assertEq(reg.headOf(repo), hm);
    }

    // ------------------------------------------------------------------ REG-07
    // Replay across role epochs.

    function test_REG07_OwnershipRoundTripDoesNotReviveASignature() public {
        uint256 deadline = type(uint256).max;
        bytes memory sig = _sig(ownerKey, repo, bytes32(0), CID, URI, owner, deadline);

        // A pending transfer changes no role: the owner is still the owner and its signature stands.
        vm.prank(owner);
        reg.transferRepoOwnership(repo, stranger);
        assertEq(reg.roleEpoch(repo), 1);
        uint256 snap = vm.snapshotState();
        _relay(repo, bytes32(0), CID, URI, owner, deadline, sig);
        vm.revertToState(snap);

        vm.prank(stranger);
        reg.acceptRepoOwnership(repo);
        // Not a writer any more.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, owner));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, owner, deadline, sig);

        // Ownership comes back: same owner, same nonce, same head as when it signed, but epoch 3.
        vm.prank(stranger);
        reg.transferRepoOwnership(repo, owner);
        vm.prank(owner);
        reg.acceptRepoOwnership(repo);
        assertEq(reg.getRepo(repo).owner, owner);
        assertEq(reg.nonces(repo, owner), 0);
        assertEq(reg.headOf(repo), bytes32(0));
        assertEq(reg.roleEpoch(repo), 3);
        _expectInvalidSig(repo, bytes32(0), CID, URI, owner, deadline, sig);
    }

    function test_REG07_ReinstatedMaintainerDoesNotReviveASignature() public {
        _setMaintainer(maintainer);
        uint256 deadline = type(uint256).max;
        bytes memory sig = _sig(maintainerKey, repo, bytes32(0), CID, URI, maintainer, deadline);

        _setMaintainer(address(0));
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, maintainer));
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, maintainer, deadline, sig);

        _setMaintainer(maintainer);
        assertTrue(reg.isRepoWriter(repo, maintainer));
        _expectInvalidSig(repo, bytes32(0), CID, URI, maintainer, deadline, sig);
    }

    /// @dev The pending owner holds no power until it accepts, and a cancelled one never does.
    function test_REG07_PendingOwnerHasNoPower() public {
        vm.prank(owner);
        reg.transferRepoOwnership(repo, stranger);

        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, stranger));
        reg.pushCommit(repo, bytes32(0), CID, URI);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, stranger));
        reg.setMaintainer(repo, stranger);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoOwner.selector, repo, stranger));
        reg.transferRepoOwnership(repo, stranger);
        vm.stopPrank();

        vm.prank(owner);
        reg.transferRepoOwnership(repo, address(0));
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotPendingRepoOwner.selector, repo, stranger));
        vm.prank(stranger);
        reg.acceptRepoOwnership(repo);
    }

    // ------------------------------------------------------------------ REG-08
    // Lineage: cycles, missing bases, unilateral claims.

    function test_REG08_MissingBaseIsNeverLinkedRetroactively() public {
        bytes32 future = ModelHubSpec.repoId("org/future");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.BaseRepoNotFound.selector, future));
        vm.prank(stranger);
        reg.createRepo("org/child", future, FINETUNE);
        assertFalse(reg.repoExists(ModelHubSpec.repoId("org/child")));

        _create(owner, "org/future", bytes32(0), BASE);
        assertEq(reg.derivativeCount(future), 0);
        assertEq(reg.repoCount(), 2);
    }

    function testFuzz_REG08_LineageIsAcyclicAndRooted(uint256 seed, uint8 count) public {
        uint256 n = bound(count, 1, 40);
        bytes32[] memory ids = new bytes32[](n + 1);
        ids[0] = repo;
        for (uint256 i = 1; i <= n; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            uint8 rel = uint8(r % 5);
            bytes32 base = rel == 0 ? bytes32(0) : ids[(r >> 8) % i];
            ids[i] = _create(
                i % 2 == 0 ? owner : stranger,
                string.concat("fz/r", vm.toString(i)),
                base,
                IModelRegistry.ModelRelation(rel)
            );
        }
        uint256 total = reg.repoCount();
        assertEq(total, n + 1);
        uint256 edges;
        for (uint256 i = 0; i < total; ++i) {
            bytes32 id = reg.repoIdAt(i);
            assertEq(id, ids[i]);
            edges += reg.derivativeCount(id);
            // Walk to the root: it must end within `total` steps and every base is older.
            bytes32 cur = id;
            uint256 hops;
            while (true) {
                IModelRegistry.Repo memory r = reg.getRepo(cur);
                if (r.baseRepoId == bytes32(0)) {
                    assertEq(uint8(r.relation), 0);
                    break;
                }
                assertTrue(uint8(r.relation) != 0);
                assertLe(reg.getRepo(r.baseRepoId).createdAt, r.createdAt);
                assertTrue(r.baseRepoId != cur);
                cur = r.baseRepoId;
                assertLt(++hops, total, "cycle");
            }
        }
        // Every derived repository appears in exactly one derivative list.
        uint256 derived;
        for (uint256 i = 0; i < total; ++i) {
            if (reg.getRepo(ids[i]).baseRepoId != bytes32(0)) ++derived;
        }
        assertEq(edges, derived);
    }

    /// @dev Residual, by design: a lineage edge is the child's claim. It costs the base nothing
    ///      but an entry in its (paged) derivative list and gives the child no power over it.
    function test_REG08_LineageClaimNeedsNoConsentAndGrantsNothing() public {
        bytes32 h = _push(owner, repo, CID, URI);
        bytes32 before = _repoSnapshot(repo);

        bytes32 child = _create(stranger, "evil/finetune-of-base", repo, FINETUNE);
        assertEq(reg.derivativeAt(repo, 0), child);
        assertEq(_repoSnapshot(repo), before, "base record untouched");
        assertFalse(reg.isRepoWriter(repo, stranger));

        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.NotRepoWriter.selector, repo, stranger));
        vm.prank(stranger);
        reg.pushCommit(repo, h, CID2, URI);
        // The base's commit cannot be adopted as a parent in the child either.
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.ParentMismatch.selector, child, bytes32(0), h));
        vm.prank(stranger);
        reg.pushCommit(child, h, CID2, URI);
    }

    // ------------------------------------------------------------------ REG-09
    // Slug squatting (residual, by design: permissionless first come, first served).

    function test_REG09_SlugFrontRunIsNotPrevented() public {
        // The victim's createRepo("victim/model") is seen in the mempool and copied.
        bytes32 id = _create(stranger, "victim/model", bytes32(0), BASE);
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoAlreadyExists.selector, id));
        vm.prank(owner);
        reg.createRepo("victim/model", bytes32(0), BASE);
        assertEq(reg.getRepo(id).owner, stranger);
        // `/` is not a namespace: owning "org/base-7b" reserves nothing under "org/".
        _create(stranger, "org/base-7b-official", bytes32(0), BASE);
    }

    // ------------------------------------------------------------------ REG-10
    // Commit overwrite.

    function testFuzz_REG10_SameContentEverywhere_NoHashRepeatsAndNothingIsRewritten(uint256 seed, uint8 count) public {
        uint256 n = bound(count, 2, 24);
        bytes32 twin = _create(owner, "org/twin", bytes32(0), BASE);
        bytes32[] memory hashes = new bytes32[](n);
        bytes32[] memory snaps = new bytes32[](n);
        for (uint256 i = 0; i < n; ++i) {
            bytes32 id = (seed >> i) & 1 == 0 ? repo : twin;
            // Identical content on every push, in both repositories.
            hashes[i] = _push(owner, id, CID, URI);
            snaps[i] = _snapshot(hashes[i]);
            assertEq(reg.repoOfCommit(hashes[i]), id);
            for (uint256 j = 0; j < i; ++j) {
                assertTrue(hashes[j] != hashes[i], "hash repeated");
                assertEq(_snapshot(hashes[j]), snaps[j], "commit rewritten");
            }
        }
        assertEq(reg.commitCount(repo) + reg.commitCount(twin), n);
    }
}

// =============================================================================
// Stateful invariants
// =============================================================================

/// @dev Drives the registry with four keys through every state-changing entry point and counts
///      anything that should have been impossible. `fail_on_revert` is off in foundry.toml, so the
///      handler records violations in counters instead of reverting.
contract RegistryHandler is Test {
    ModelRegistry public immutable reg;

    address[4] public actors;
    uint256[4] internal keys;

    bytes32[] public repos;
    bytes32[] public commits;
    mapping(bytes32 commitHash => bytes32) public snapshotOf;
    mapping(bytes32 repoId => uint256) public indexOfRepo;
    mapping(bytes32 repoId => uint256) public roleChanges;
    mapping(bytes32 repoId => uint256) public pushes;
    mapping(bytes32 repoId => mapping(address => uint256)) public nonceMoves;

    uint256 public unauthorizedPushes;
    uint256 public unauthorizedRoleChanges;
    uint256 public authorizedFailures;
    uint256 public overwrites;

    constructor(ModelRegistry reg_) {
        reg = reg_;
        for (uint256 i = 0; i < 4; ++i) {
            (actors[i], keys[i]) = makeAddrAndKey(string.concat("actor", vm.toString(i)));
        }
    }

    function repoCount() external view returns (uint256) {
        return repos.length;
    }

    function commitCount() external view returns (uint256) {
        return commits.length;
    }

    /// @dev Half of the time the repository's owner, otherwise any actor.
    function _actor(uint256 a, bytes32 id) private view returns (uint256 idx) {
        idx = (a >> 1) % 4;
        if (a & 1 == 0) {
            address o = reg.getRepo(id).owner;
            for (uint256 i = 0; i < 4; ++i) {
                if (actors[i] == o) return i;
            }
        }
    }

    function createRepo(uint256 a, uint256 baseSeed, uint8 rel) external {
        if (repos.length >= 12) return;
        rel = uint8(bound(rel, 0, 4));
        bytes32 base = (rel == 0 || repos.length == 0) ? bytes32(0) : repos[baseSeed % repos.length];
        if (base == bytes32(0)) rel = 0;
        vm.prank(actors[a % 4]);
        bytes32 id =
            reg.createRepo(string.concat("inv/r", vm.toString(repos.length)), base, IModelRegistry.ModelRelation(rel));
        indexOfRepo[id] = repos.length;
        repos.push(id);
    }

    function push(uint256 r, uint256 a, bool signed, bool staleParent, uint256 salt) external {
        if (repos.length == 0) return;
        bytes32 id = repos[r % repos.length];
        uint256 idx = _actor(a, id);
        bytes32 head = reg.headOf(id);
        bytes32 parent = staleParent ? keccak256(abi.encode(head, salt)) : head;
        bool allowed = reg.isRepoWriter(id, actors[idx]) && !staleParent;
        string memory cid = string.concat("cid-", vm.toString(salt % 4));
        (bool ok, bytes32 h) = signed ? _pushSigned(id, idx, parent, cid) : _pushDirect(id, idx, parent, cid);
        if (!ok) {
            if (allowed) ++authorizedFailures;
            return;
        }
        if (!allowed) ++unauthorizedPushes;
        if (snapshotOf[h] != bytes32(0)) ++overwrites;
        snapshotOf[h] = keccak256(abi.encode(reg.getCommit(h)));
        commits.push(h);
        ++pushes[id];
    }

    function _pushDirect(bytes32 id, uint256 idx, bytes32 parent, string memory cid)
        private
        returns (bool ok, bytes32 h)
    {
        vm.prank(actors[idx]);
        try reg.pushCommit(id, parent, cid, "") returns (bytes32 x) {
            (ok, h) = (true, x);
        } catch {}
    }

    function _pushSigned(bytes32 id, uint256 idx, bytes32 parent, string memory cid)
        private
        returns (bool ok, bytes32 h)
    {
        address who = actors[idx];
        uint256 deadline = block.timestamp + 1;
        bytes memory sig = _sign(keys[idx], reg.hashPushCommit(id, parent, cid, "", who, deadline));
        try reg.pushCommitBySig(id, parent, cid, "", who, deadline, sig) returns (bytes32 x) {
            (ok, h) = (true, x);
            ++nonceMoves[id][who];
        } catch {}
    }

    function _sign(uint256 key, bytes32 digest) private pure returns (bytes memory) {
        (uint8 v, bytes32 rr, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(rr, s, v);
    }

    function setMaintainer(uint256 r, uint256 a, uint256 m) external {
        if (repos.length == 0) return;
        bytes32 id = repos[r % repos.length];
        address who = actors[_actor(a, id)];
        bool allowed = reg.getRepo(id).owner == who;
        vm.prank(who);
        try reg.setMaintainer(id, m % 5 == 4 ? address(0) : actors[m % 4]) {
            if (!allowed) ++unauthorizedRoleChanges;
            ++roleChanges[id];
        } catch {
            if (allowed) ++authorizedFailures;
        }
    }

    function transferOwnership(uint256 r, uint256 a, uint256 to) external {
        if (repos.length == 0) return;
        bytes32 id = repos[r % repos.length];
        address who = actors[_actor(a, id)];
        bool allowed = reg.getRepo(id).owner == who;
        vm.prank(who);
        try reg.transferRepoOwnership(id, to % 5 == 4 ? address(0) : actors[to % 4]) {
            if (!allowed) ++unauthorizedRoleChanges;
        } catch {
            if (allowed) ++authorizedFailures;
        }
    }

    function acceptOwnership(uint256 r, uint256 a) external {
        if (repos.length == 0) return;
        bytes32 id = repos[r % repos.length];
        address who = actors[a % 4];
        bool allowed = reg.getRepo(id).pendingOwner == who;
        vm.prank(who);
        try reg.acceptRepoOwnership(id) {
            if (!allowed) ++unauthorizedRoleChanges;
            ++roleChanges[id];
        } catch {
            if (allowed) ++authorizedFailures;
        }
    }

    function invalidateNonce(uint256 r, uint256 a) external {
        if (repos.length == 0) return;
        bytes32 id = repos[r % repos.length];
        address who = actors[a % 4];
        vm.prank(who);
        reg.invalidateNonce(id);
        ++nonceMoves[id][who];
    }
}

contract ModelRegistryInvariantTest is Test {
    ModelRegistry internal reg;
    RegistryHandler internal handler;

    function setUp() public {
        reg = new ModelRegistry();
        handler = new RegistryHandler(reg);
        targetContract(address(handler));
    }

    /// @dev Nobody but a current writer appends; nobody but the owner / pending owner moves a
    ///      role; an entitled caller is never refused; no commit slot is written twice.
    function invariant_NoAuthorizationBypassNoOverwrite() public view {
        assertEq(handler.unauthorizedPushes(), 0, "unauthorized push");
        assertEq(handler.unauthorizedRoleChanges(), 0, "unauthorized role change");
        assertEq(handler.authorizedFailures(), 0, "entitled caller refused");
        assertEq(handler.overwrites(), 0, "commit overwritten");
    }

    /// @dev Every repository: an owner, an exact role epoch, a linear history that ends at the
    ///      head, and a base that is older than itself.
    function invariant_ReposHistoriesAndLineage() public view {
        uint256 n = handler.repoCount();
        assertEq(reg.repoCount(), n);
        for (uint256 i = 0; i < n; ++i) {
            bytes32 id = handler.repos(i);
            assertEq(reg.repoIdAt(i), id);
            IModelRegistry.Repo memory r = reg.getRepo(id);
            assertTrue(r.owner != address(0));
            assertTrue(r.maintainer == address(0) || reg.isRepoWriter(id, r.maintainer));
            assertEq(r.roleEpoch, 1 + handler.roleChanges(id), "epoch counts role changes exactly");
            assertEq(r.commitCount, handler.pushes(id));
            if (r.baseRepoId == bytes32(0)) {
                assertEq(uint8(r.relation), 0);
            } else {
                assertTrue(uint8(r.relation) != 0);
                assertLt(handler.indexOfRepo(r.baseRepoId), i, "base is older");
            }

            bytes32 cur = r.headCommitHash;
            for (uint256 k = r.commitCount; k > 0; --k) {
                assertEq(reg.commitHashAt(id, k - 1), cur);
                IModelRegistry.Commit memory c = reg.getCommit(cur);
                assertEq(c.repoId, id);
                assertEq(c.index, k - 1);
                cur = c.parentHash;
            }
            assertEq(cur, bytes32(0), "history starts at the zero parent");

            for (uint256 j = 0; j < 4; ++j) {
                address actor = handler.actors(j);
                assertEq(reg.nonces(id, actor), handler.nonceMoves(id, actor), "nonce moved by its signer only");
            }
        }
    }

    /// @dev Append-only: every commit ever returned still reads back byte for byte.
    function invariant_CommitsAreImmutable() public view {
        uint256 n = handler.commitCount();
        for (uint256 i = 0; i < n; ++i) {
            bytes32 h = handler.commits(i);
            assertTrue(reg.commitExists(h));
            assertEq(keccak256(abi.encode(reg.getCommit(h))), handler.snapshotOf(h));
        }
    }
}
