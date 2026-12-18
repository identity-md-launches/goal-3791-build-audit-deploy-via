// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ModelRegistry} from "../../../src/ModelRegistry.sol";
import {IModelRegistry} from "../../../src/interfaces/IModelRegistry.sol";
import {MockERC1271Wallet} from "../../mocks/MockERC1271Wallet.sol";
import {HubHandlerBase} from "./HubHandlerBase.sol";

/// @notice Drives ModelRegistry with six EOAs and one ERC-1271 wallet: repositories and lineage,
///         cold ownership transfers, hot maintainer rotations, direct and signed pushes, nonce
///         invalidation, and the hostile variants of each. Keeps an independent ghost copy of
///         every repository, commit, role and nonce.
contract HubRegistryHandler is HubHandlerBase {
    bytes32 private constant PUSH_TYPEHASH = keccak256(
        "PushCommit(bytes32 repoId,bytes32 parentHash,string manifestCID,string changelogURI,address signer,uint256 nonce,uint256 deadline,uint64 roleEpoch)"
    );
    bytes32 private constant COMMIT_TYPEHASH = keccak256(
        "ModelCommit(uint256 chainId,address registry,bytes32 repoId,bytes32 parentHash,uint64 index,string manifestCID,string changelogURI)"
    );
    uint256 private constant SLUGS = 12;

    MockERC1271Wallet public immutable wallet;
    bytes32 private immutable _domainSeparator;

    struct GRepo {
        bool exists;
        address owner;
        address pendingOwner;
        address maintainer;
        uint64 epoch;
        uint64 createdAt;
        uint8 relation;
        bytes32 base;
        uint256 order;
        string slug;
    }

    struct GCommit {
        bytes32 parent;
        bytes32 repoId;
        uint64 index;
        uint64 timestamp;
        address author;
        bytes32 cidHash;
        bytes32 uriHash;
    }

    mapping(bytes32 => GRepo) private _g;
    bytes32[] private _repoIds;
    mapping(bytes32 => bytes32[]) private _history;
    mapping(bytes32 => bytes32[]) private _derivs;
    mapping(bytes32 => GCommit) private _commits;
    mapping(bytes32 => mapping(address => uint256)) private _nonce;
    mapping(address => uint256) private _keyOf;
    uint256 private _cidCounter;
    bytes private _lastSignedCall;

    constructor(ModelRegistry registry_) HubHandlerBase(registry_) {
        wallet = new MockERC1271Wallet(actor(1));
        _domainSeparator = _domain("ModelRegistry", address(registry_));
        for (uint256 i = 0; i < ACTORS; ++i) {
            _keyOf[actor(i)] = actorKey(i);
        }
        _keyOf[address(wallet)] = actorKey(1);
        _declare("createRepo");
        _declare("transferRepoOwnership");
        _declare("acceptRepoOwnership");
        _declare("setMaintainer");
        _declare("pushCommit");
        _declare("pushCommitBySig.eoa");
        _declare("pushCommitBySig.erc1271");
        _declare("pushCommitBySig.replay");
        _declare("invalidateNonce");
    }

    function selectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](7);
        s[0] = this.createRepo.selector;
        s[1] = this.transferOwnership.selector;
        s[2] = this.acceptOwnership.selector;
        s[3] = this.setMaintainer.selector;
        s[4] = this.pushCommit.selector;
        s[5] = this.pushCommitBySig.selector;
        s[6] = this.invalidateNonce.selector;
    }

    /// @notice Six EOAs and, as index 6, the ERC-1271 wallet controlled by actor 1.
    function account(uint256 i) public view returns (address) {
        i %= ACTORS + 1;
        return i == ACTORS ? address(wallet) : actor(i);
    }

    function ghostRepoCount() external view returns (uint256) {
        return _repoIds.length;
    }

    function ghostCommitCount(bytes32 repoId) external view returns (uint256) {
        return _history[repoId].length;
    }

    function ghostRepoIdAt(uint256 i) external view returns (bytes32) {
        return _repoIds[i];
    }

    // ------------------------------------------------------------------- seed

    /// @notice A base repository with two commits and a fine-tune of it with one, so the other
    ///         handlers have real commits from the first call of every run.
    function seed() external {
        bytes32 baseId = doCreateRepo(actor(0), "org-0/model.0", bytes32(0), 0, true);
        doPush(baseId, actor(0), bytes32(0), "bafy-seed-0", true);
        doPush(baseId, actor(0), _head(baseId), "bafy-seed-1", true);
        bytes32 ftId = doCreateRepo(address(wallet), "org-1/model.1", baseId, 1, true);
        doPush(ftId, address(wallet), bytes32(0), "bafy-seed-2", true);
    }

    // ------------------------------------------------------------ fuzz entry

    function createRepo(uint256 seed_) external {
        address caller = account(_sub(seed_, 0));
        string memory slug;
        bool slugValid = true;
        if (_sub(seed_, 1) % 10 == 0) {
            slugValid = false;
            slug = ["ab", "Bad/Slug", "-lead", "trail-", "sp ace"][_sub(seed_, 2) % 5];
        } else {
            uint256 i = _sub(seed_, 2) % SLUGS;
            slug = string.concat("org-", vm.toString(i % 3), "/model.", vm.toString(i));
        }
        bytes32 base;
        uint8 relation;
        if (_repoIds.length != 0 && _sub(seed_, 3) % 3 != 0) {
            base = _repoIds[_sub(seed_, 4) % _repoIds.length];
            relation = uint8(1 + _sub(seed_, 5) % 4);
        }
        uint256 hostile = _sub(seed_, 6) % 10;
        if (hostile == 0) relation = relation == 0 ? 2 : 0; // BASE with a base, or a derivative without
        if (hostile == 1) {
            base = keccak256(abi.encode("unknown-base", seed_));
            relation = 3;
        }
        doCreateRepo(caller, slug, base, relation, slugValid);
    }

    function transferOwnership(uint256 seed_) external {
        bytes32 repoId = _repo(seed_);
        if (repoId == bytes32(0)) return;
        address caller = _sub(seed_, 1) % 5 == 0 ? account(_sub(seed_, 2)) : _g[repoId].owner;
        address to = _sub(seed_, 3) % 9 == 0 ? address(0) : account(_sub(seed_, 4));
        doTransfer(repoId, caller, to);
    }

    function acceptOwnership(uint256 seed_) external {
        bytes32 repoId = _repoWithPending(seed_);
        if (repoId == bytes32(0)) return;
        address pending = _g[repoId].pendingOwner;
        address caller = (_sub(seed_, 1) % 5 == 0 || pending == address(0)) ? account(_sub(seed_, 2)) : pending;
        doAccept(repoId, caller);
    }

    function setMaintainer(uint256 seed_) external {
        bytes32 repoId = _repo(seed_);
        if (repoId == bytes32(0)) return;
        address caller = _sub(seed_, 1) % 5 == 0 ? account(_sub(seed_, 2)) : _g[repoId].owner;
        address maintainer = _sub(seed_, 3) % 7 == 0 ? address(0) : account(_sub(seed_, 4));
        doSetMaintainer(repoId, caller, maintainer);
    }

    function pushCommit(uint256 seed_) external {
        bytes32 repoId = _repo(seed_);
        if (repoId == bytes32(0)) return;
        address caller = _writer(repoId, seed_);
        bytes32 parent = _sub(seed_, 5) % 7 == 0 ? keccak256(abi.encode("stale", seed_)) : _head(repoId);
        bool emptyCid = _sub(seed_, 6) % 11 == 0;
        doPush(repoId, caller, parent, emptyCid ? "" : _nextCid(), !emptyCid);
    }

    /// @param seed_ picks the repository, the signer, the relayer and one of six modes: a valid
    ///        signature, an expired one, one by the wrong key, one over a wrong nonce, one over a
    ///        stale role epoch, or the replay of the last accepted signed push.
    function pushCommitBySig(uint256 seed_) external {
        bytes32 repoId = _repo(seed_);
        if (repoId == bytes32(0)) return;
        uint256 mode = _sub(seed_, 7) % 10;
        if (mode > 5) mode = 0;
        if (mode == 5) {
            if (_lastSignedCall.length == 0) return;
            (bool replayed,) = address(registry).call(_lastSignedCall);
            _note("pushCommitBySig.replay", false, replayed);
            return;
        }
        doPushBySig(repoId, _writer(repoId, seed_), actor(_sub(seed_, 8)), mode);
    }

    function invalidateNonce(uint256 seed_) external {
        bytes32 repoId = _sub(seed_, 1) % 9 == 0 ? keccak256("no-such-repo") : _repo(seed_);
        if (repoId == bytes32(0)) return;
        address caller = account(_sub(seed_, 2));
        bool expected = _g[repoId].exists;
        bool ok;
        vm.prank(caller);
        try registry.invalidateNonce(repoId) returns (uint256 newNonce) {
            ok = true;
            if (newNonce != _nonce[repoId][caller] + 1) _violate("invalidateNonce: wrong nonce returned");
            _nonce[repoId][caller] = newNonce;
        } catch {}
        _note("invalidateNonce", expected, ok);
    }

    // --------------------------------------------------------------- directed

    function doCreateRepo(address caller, string memory slug, bytes32 base, uint8 relation, bool slugValid)
        public
        returns (bytes32 repoId)
    {
        repoId = keccak256(bytes(slug));
        bool expected = slugValid && !_g[repoId].exists
            && (relation == 0 ? base == bytes32(0) : (base != bytes32(0) && _g[base].exists));
        bool ok;
        vm.prank(caller);
        try registry.createRepo(slug, base, IModelRegistry.ModelRelation(relation)) returns (bytes32 id) {
            ok = true;
            if (id != repoId) _violate("createRepo: repoId is not keccak256(slug)");
            if (_g[repoId].exists) _violate("createRepo: overwrote an existing repository");
            GRepo storage r = _g[repoId];
            r.exists = true;
            r.owner = caller;
            r.epoch = 1;
            r.createdAt = uint64(block.timestamp);
            r.relation = relation;
            r.base = base;
            r.order = _repoIds.length;
            r.slug = slug;
            _repoIds.push(repoId);
            if (base != bytes32(0)) _derivs[base].push(repoId);
        } catch {}
        _note("createRepo", expected, ok);
    }

    function doTransfer(bytes32 repoId, address caller, address to) public {
        GRepo storage r = _g[repoId];
        bool expected = caller == r.owner;
        bool ok;
        vm.prank(caller);
        try registry.transferRepoOwnership(repoId, to) {
            ok = true;
            r.pendingOwner = to;
        } catch {}
        _note("transferRepoOwnership", expected, ok);
    }

    function doAccept(bytes32 repoId, address caller) public {
        GRepo storage r = _g[repoId];
        bool expected = caller == r.pendingOwner;
        bool ok;
        vm.prank(caller);
        try registry.acceptRepoOwnership(repoId) {
            ok = true;
            r.owner = caller;
            r.pendingOwner = address(0);
            r.maintainer = address(0); // a new cold owner never inherits the old hot key
            ++r.epoch;
        } catch {}
        _note("acceptRepoOwnership", expected, ok);
    }

    function doSetMaintainer(bytes32 repoId, address caller, address maintainer) public {
        GRepo storage r = _g[repoId];
        bool expected = caller == r.owner;
        bool ok;
        vm.prank(caller);
        try registry.setMaintainer(repoId, maintainer) {
            ok = true;
            r.maintainer = maintainer;
            ++r.epoch;
        } catch {}
        _note("setMaintainer", expected, ok);
    }

    function doPush(bytes32 repoId, address caller, bytes32 parent, string memory cid, bool cidValid)
        public
        returns (bytes32 commitHash)
    {
        string memory uri = string.concat("ipfs://changelog/", cid);
        bool expected = _isWriter(repoId, caller) && cidValid && parent == _head(repoId);
        bool ok;
        vm.prank(caller);
        try registry.pushCommit(repoId, parent, cid, uri) returns (bytes32 h) {
            ok = true;
            commitHash = h;
            _record(repoId, parent, cid, uri, caller, h);
        } catch {}
        _note("pushCommit", expected, ok);
    }

    struct SignedPush {
        bytes32 repoId;
        bytes32 parent;
        string cid;
        string uri;
        address signer;
        uint256 deadline;
        bytes signature;
    }

    /// @param mode 0 valid, 1 expired, 2 wrong key, 3 wrong nonce, 4 stale role epoch.
    function doPushBySig(bytes32 repoId, address signer, address relayer, uint256 mode)
        public
        returns (bytes32 commitHash)
    {
        SignedPush memory a;
        a.repoId = repoId;
        a.parent = _head(repoId);
        a.cid = _nextCid();
        a.uri = string.concat("ar://changelog/", a.cid);
        a.signer = signer;
        a.deadline = mode == 1 ? block.timestamp - 1 : block.timestamp + 1 hours;
        a.signature = _signPush(a, mode);
        bool expected = mode == 0 && _isWriter(repoId, signer);
        bool ok;
        vm.prank(relayer);
        try registry.pushCommitBySig(a.repoId, a.parent, a.cid, a.uri, a.signer, a.deadline, a.signature) returns (
            bytes32 h
        ) {
            ok = true;
            commitHash = h;
            ++_nonce[repoId][signer];
            _record(repoId, a.parent, a.cid, a.uri, signer, h);
            _lastSignedCall = abi.encodeCall(
                registry.pushCommitBySig, (a.repoId, a.parent, a.cid, a.uri, a.signer, a.deadline, a.signature)
            );
        } catch {}
        _note(signer.code.length == 0 ? "pushCommitBySig.eoa" : "pushCommitBySig.erc1271", expected, ok);
    }

    function _signPush(SignedPush memory a, uint256 mode) private view returns (bytes memory) {
        uint256 nonce = _nonce[a.repoId][a.signer];
        if (mode == 3) nonce = nonce == 0 ? 1 : nonce - 1;
        uint64 epoch = _g[a.repoId].epoch;
        if (mode == 4) epoch -= 1;
        bytes32 structHash = keccak256(
            abi.encode(
                PUSH_TYPEHASH,
                a.repoId,
                a.parent,
                keccak256(bytes(a.cid)),
                keccak256(bytes(a.uri)),
                a.signer,
                nonce,
                a.deadline,
                epoch
            )
        );
        uint256 key = mode == 2 ? uint256(keccak256("modelhub.invariant.stranger")) : _keyOf[a.signer];
        return _sign(key, keccak256(abi.encodePacked("\x19\x01", _domainSeparator, structHash)));
    }

    // ----------------------------------------------------------------- checks

    /// @notice Every repository and every commit equals its ghost record: nothing was removed,
    ///         rewritten or reordered, and each history is one linear parent chain.
    function checkHistory() external view {
        uint256 n = _repoIds.length;
        assertEq(registry.repoCount(), n, "repoCount");
        for (uint256 i = 0; i < n; ++i) {
            bytes32 repoId = _repoIds[i];
            assertEq(registry.repoIdAt(i), repoId, "repo enumeration is append-only");
            _checkRepo(repoId);
            _checkCommits(repoId);
        }
    }

    function _checkRepo(bytes32 repoId) private view {
        IModelRegistry.Repo memory r = registry.getRepo(repoId);
        GRepo storage x = _g[repoId];
        assertEq(r.owner, x.owner, "owner");
        assertEq(r.pendingOwner, x.pendingOwner, "pendingOwner");
        assertEq(r.maintainer, x.maintainer, "maintainer");
        assertEq(r.roleEpoch, x.epoch, "roleEpoch");
        assertEq(r.createdAt, x.createdAt, "createdAt is immutable");
        assertEq(uint8(r.relation), x.relation, "relation is immutable");
        assertEq(r.baseRepoId, x.base, "base is immutable");
        assertEq(r.commitCount, _history[repoId].length, "commitCount");
        assertEq(r.headCommitHash, _head(repoId), "head");
        assertEq(registry.slugOf(repoId), x.slug, "slug is immutable");
        assertTrue(r.owner != address(0), "a repository always has an owner");
    }

    function _checkCommits(bytes32 repoId) private view {
        bytes32[] storage list = _history[repoId];
        bytes32 previous;
        uint64 previousTime;
        for (uint256 j = 0; j < list.length; ++j) {
            bytes32 h = list[j];
            assertEq(registry.commitHashAt(repoId, j), h, "history is append-only");
            IModelRegistry.Commit memory c = registry.getCommit(h);
            GCommit storage x = _commits[h];
            assertEq(c.commitHash, h, "commitHash");
            assertEq(c.parentHash, previous, "parent is the previous commit");
            assertEq(c.parentHash, x.parent, "parentHash is immutable");
            assertEq(c.repoId, repoId, "commit repo");
            assertEq(c.index, j, "commit index");
            assertEq(c.timestamp, x.timestamp, "timestamp is immutable");
            assertGe(c.timestamp, previousTime, "timestamps never go back");
            assertEq(c.author, x.author, "author is immutable");
            assertEq(keccak256(bytes(c.manifestCID)), x.cidHash, "manifestCID is immutable");
            assertEq(keccak256(bytes(c.changelogURI)), x.uriHash, "changelogURI is immutable");
            assertEq(registry.repoOfCommit(h), repoId, "repoOfCommit");
            previous = h;
            previousTime = c.timestamp;
        }
    }

    /// @notice The Model Tree is a forest: every derivative names an older existing repository,
    ///         every walk to the root ends at a BASE, and the derivative lists are append-only.
    function checkLineage() external view {
        uint256 n = _repoIds.length;
        for (uint256 i = 0; i < n; ++i) {
            bytes32 repoId = _repoIds[i];
            GRepo storage x = _g[repoId];
            if (x.relation == 0) {
                assertEq(x.base, bytes32(0), "BASE has no base");
            } else {
                assertTrue(registry.repoExists(x.base), "base exists");
                assertLt(_g[x.base].order, i, "base is older than its derivative");
            }
            bytes32 cursor = repoId;
            uint256 steps;
            while (true) {
                IModelRegistry.Repo memory r = registry.getRepo(cursor);
                if (r.baseRepoId == bytes32(0)) {
                    assertEq(uint8(r.relation), 0, "a root is a BASE");
                    break;
                }
                assertLt(_g[r.baseRepoId].order, _g[cursor].order, "lineage only points back");
                cursor = r.baseRepoId;
                assertLt(++steps, n, "lineage is acyclic");
            }
            bytes32[] storage kids = _derivs[repoId];
            assertEq(registry.derivativeCount(repoId), kids.length, "derivativeCount");
            for (uint256 j = 0; j < kids.length; ++j) {
                assertEq(registry.derivativeAt(repoId, j), kids[j], "derivatives are append-only");
                assertEq(registry.getRepo(kids[j]).baseRepoId, repoId, "derivative names its base");
            }
        }
    }

    /// @notice Only the cold owner and the hot maintainer of a repository are writers of it, and
    ///         every nonce is exactly what the accepted signed pushes and invalidations made it.
    function checkRoles() external view {
        uint256 n = _repoIds.length;
        for (uint256 i = 0; i < n; ++i) {
            bytes32 repoId = _repoIds[i];
            for (uint256 a = 0; a <= ACTORS; ++a) {
                address who = account(a);
                assertEq(registry.isRepoWriter(repoId, who), _isWriter(repoId, who), "writer set");
                assertEq(registry.nonces(repoId, who), _nonce[repoId][who], "nonce");
            }
            assertFalse(registry.isRepoWriter(repoId, address(0)), "zero is never a writer");
        }
    }

    // --------------------------------------------------------------- internal

    function _record(
        bytes32 repoId,
        bytes32 parent,
        string memory cid,
        string memory uri,
        address author,
        bytes32 commitHash
    ) private {
        uint64 index = uint64(_history[repoId].length);
        bytes32 expectedHash = keccak256(
            abi.encode(
                COMMIT_TYPEHASH,
                block.chainid,
                address(registry),
                repoId,
                parent,
                index,
                keccak256(bytes(cid)),
                keccak256(bytes(uri))
            )
        );
        if (commitHash != expectedHash) _violate("push: commit hash differs from the specified preimage");
        if (_commits[commitHash].repoId != bytes32(0)) _violate("push: commit hash reused");
        _commits[commitHash] = GCommit({
            parent: parent,
            repoId: repoId,
            index: index,
            timestamp: uint64(block.timestamp),
            author: author,
            cidHash: keccak256(bytes(cid)),
            uriHash: keccak256(bytes(uri))
        });
        _history[repoId].push(commitHash);
    }

    function _repo(uint256 seed_) private view returns (bytes32) {
        uint256 n = _repoIds.length;
        return n == 0 ? bytes32(0) : _repoIds[_sub(seed_, 100) % n];
    }

    function _repoWithPending(uint256 seed_) private view returns (bytes32) {
        uint256 n = _repoIds.length;
        if (n == 0) return bytes32(0);
        uint256 start = _sub(seed_, 100) % n;
        for (uint256 k = 0; k < n; ++k) {
            bytes32 repoId = _repoIds[(start + k) % n];
            if (_g[repoId].pendingOwner != address(0)) return repoId;
        }
        return _repoIds[start];
    }

    /// @dev Mostly a real writer (owner or maintainer), sometimes anybody.
    function _writer(bytes32 repoId, uint256 seed_) private view returns (address) {
        uint256 pick = _sub(seed_, 101) % 6;
        if (pick == 0) return account(_sub(seed_, 102));
        GRepo storage r = _g[repoId];
        if (pick <= 2 && r.maintainer != address(0)) return r.maintainer;
        return r.owner;
    }

    function _isWriter(bytes32 repoId, address who) private view returns (bool) {
        GRepo storage r = _g[repoId];
        return r.exists && who != address(0) && (who == r.owner || who == r.maintainer);
    }

    function _head(bytes32 repoId) private view returns (bytes32) {
        bytes32[] storage list = _history[repoId];
        return list.length == 0 ? bytes32(0) : list[list.length - 1];
    }

    function _nextCid() private returns (string memory) {
        return string.concat("bafybeihub", vm.toString(++_cidCounter));
    }
}
