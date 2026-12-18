// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ModelRegistry} from "../../src/ModelRegistry.sol";
import {IModelRegistry} from "../../src/interfaces/IModelRegistry.sol";

/// @notice docs/audit/remediation.md, REG-01 closure: `invalidateNonce`, `NonceInvalidated` and
///         the bounded page views are reachable through the shared `IModelRegistry` ABI.
contract ModelRegistryRemediationTest is Test {
    string internal constant CID = "bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi";
    string internal constant URI = "ipfs://changelog";

    IModelRegistry internal reg;
    address internal repoOwner = makeAddr("repoOwner");
    uint256 internal maintainerKey;
    address internal maintainer;
    bytes32 internal repo;

    function setUp() public {
        reg = IModelRegistry(address(new ModelRegistry()));
        (maintainer, maintainerKey) = makeAddrAndKey("maintainer");
        vm.startPrank(repoOwner);
        repo = reg.createRepo("org/model", bytes32(0), IModelRegistry.ModelRelation.BASE);
        reg.setMaintainer(repo, maintainer);
        vm.stopPrank();
    }

    function _sign(bytes32 parent, uint256 deadline) internal view returns (bytes memory) {
        bytes32 digest = reg.hashPushCommit(repo, parent, CID, URI, maintainer, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(maintainerKey, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev A hot key withdraws a signed push through the interface; the old signature is dead
    ///      and a fresh one over the new nonce works.
    function test_REG01_InvalidateNonceThroughTheSharedInterface() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory leaked = _sign(bytes32(0), deadline);

        vm.expectEmit(true, true, true, true, address(reg));
        emit IModelRegistry.NonceInvalidated(repo, maintainer, 1);
        vm.prank(maintainer);
        assertEq(reg.invalidateNonce(repo), 1);
        assertEq(reg.nonces(repo, maintainer), 1);
        assertEq(reg.nonces(repo, repoOwner), 0, "no other signer is touched");

        vm.expectRevert(IModelRegistry.InvalidSignature.selector);
        reg.pushCommitBySig(repo, bytes32(0), CID, URI, maintainer, deadline, leaked);
        assertEq(reg.commitCount(repo), 0);

        bytes32 h = reg.pushCommitBySig(repo, bytes32(0), CID, URI, maintainer, deadline, _sign(bytes32(0), deadline));
        assertEq(reg.headOf(repo), h);
    }

    function test_REG01_InvalidateNonce_UnknownRepoReverts() public {
        bytes32 missing = keccak256("missing");
        vm.expectRevert(abi.encodeWithSelector(IModelRegistry.RepoNotFound.selector, missing));
        reg.invalidateNonce(missing);
    }

    function test_PageViewsThroughTheSharedInterface() public {
        vm.startPrank(repoOwner);
        bytes32 child = reg.createRepo("org/model-q4", repo, IModelRegistry.ModelRelation.QUANTIZED);
        bytes32 h0 = reg.pushCommit(repo, bytes32(0), CID, URI);
        bytes32 h1 = reg.pushCommit(repo, h0, CID, "");
        vm.stopPrank();

        bytes32[] memory repos = reg.repoIdsPage(0, 10);
        assertEq(repos.length, 2);
        assertEq(repos[0], repo);
        assertEq(repos[1], child);
        assertEq(reg.repoIdsPage(1, 1)[0], child);
        assertEq(reg.repoIdsPage(2, 10).length, 0, "offset at the end");

        bytes32[] memory kids = reg.derivativesPage(repo, 0, 500);
        assertEq(kids.length, 1);
        assertEq(kids[0], child);
        assertEq(reg.derivativesPage(child, 0, 10).length, 0);

        bytes32[] memory commits = reg.commitHashesPage(repo, 0, 10);
        assertEq(commits.length, 2);
        assertEq(commits[0], h0);
        assertEq(commits[1], h1);
        assertEq(reg.commitHashesPage(repo, 0, 0).length, 0, "zero limit");
    }

    function test_SharedAbi_RegistryRemediationSelectors() public pure {
        assertEq(IModelRegistry.invalidateNonce.selector, bytes4(keccak256("invalidateNonce(bytes32)")));
        assertEq(IModelRegistry.repoIdsPage.selector, bytes4(keccak256("repoIdsPage(uint256,uint256)")));
        assertEq(IModelRegistry.derivativesPage.selector, bytes4(keccak256("derivativesPage(bytes32,uint256,uint256)")));
        assertEq(
            IModelRegistry.commitHashesPage.selector, bytes4(keccak256("commitHashesPage(bytes32,uint256,uint256)"))
        );
        assertEq(IModelRegistry.NonceInvalidated.selector, keccak256("NonceInvalidated(bytes32,address,uint256)"));
    }
}
