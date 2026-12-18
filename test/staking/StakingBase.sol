// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {SecurityStaking} from "../../src/SecurityStaking.sol";
import {ISecurityStaking} from "../../src/interfaces/ISecurityStaking.sol";
import {ModelHubSpec} from "../../src/interfaces/ModelHubSpec.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockModelRegistry} from "../mocks/MockModelRegistry.sol";
import {MockDisputeResolver} from "../mocks/MockDisputeResolver.sol";
import {MockERC8004Identity} from "../mocks/MockERC8004Identity.sol";

/// @notice Shared fixture: a staking contract with a 3-seat panel (threshold 2), a 6-decimal and an
///         18-decimal stablecoin and one registered commit.
abstract contract StakingBase is Test {
    bytes32 internal constant COMMIT = keccak256("commit-1");
    bytes32 internal constant COMMIT2 = keccak256("commit-2");
    bytes32 internal constant EVIDENCE = keccak256("evidence");
    bytes32 internal constant SALT = keccak256("salt");
    string internal constant URI = "ipfs://evidence";

    SecurityStaking internal staking;
    MockModelRegistry internal registry;
    MockDisputeResolver internal resolver;
    MockERC8004Identity internal identity;
    MockERC20 internal usdc;
    MockERC20 internal dai;

    address internal owner = makeAddr("owner");
    address internal treasury = makeAddr("treasury");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal auditor = makeAddr("auditor");
    address internal challenger = makeAddr("challenger");
    address internal sponsor = makeAddr("sponsor");
    address internal stranger = makeAddr("stranger");

    uint256[] internal panelKeys;
    address[] internal panelSigners;
    uint256[] internal panelAgentIds;

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        registry = new MockModelRegistry();
        registry.setCommit(COMMIT, keccak256("repo"));
        registry.setCommit(COMMIT2, keccak256("repo"));
        identity = new MockERC8004Identity();
        resolver = new MockDisputeResolver(address(identity), feeRecipient);
        for (uint256 i = 0; i < 3; ++i) {
            (address signer, uint256 key) = makeAddrAndKey(string.concat("panel", vm.toString(i)));
            vm.prank(signer);
            uint256 agentId = identity.register();
            panelKeys.push(key);
            panelSigners.push(signer);
            panelAgentIds.push(agentId);
        }
        resolver.setPanel(panelSigners, panelAgentIds);

        usdc = new MockERC20("USD Coin", "USDC", 6);
        dai = new MockERC20("Dai", "DAI", 18);
        staking = new SecurityStaking(owner, treasury, address(registry));
        vm.startPrank(owner);
        staking.addSupportedStablecoin(address(usdc));
        staking.addSupportedStablecoin(address(dai));
        staking.setDisputeResolver(address(resolver), 2);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- helpers

    function _fund(MockERC20 token, address who, uint256 amount) internal {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(staking), type(uint256).max);
    }

    function _stakeAs(address who, bytes32 commit, MockERC20 token, uint256 amount) internal returns (uint256 id) {
        _fund(token, who, amount);
        vm.prank(who);
        id = staking.stake(commit, address(token), amount);
    }

    function _stake(uint256 amount) internal returns (uint256 id) {
        return _stakeAs(auditor, COMMIT, usdc, amount);
    }

    function _bounty(bytes32 commit, MockERC20 token, uint256 amount) internal {
        _fund(token, sponsor, amount);
        vm.prank(sponsor);
        staking.fundBounty(commit, address(token), amount);
    }

    function _commitAs(address who, uint256 id) internal {
        ISecurityStaking.Position memory p = staking.getPosition(id);
        _fund(MockERC20(p.token), who, p.bond);
        bytes32 commitment = staking.computeCommitment(id, who, EVIDENCE, SALT);
        vm.prank(who);
        staking.commitChallenge(id, commitment);
    }

    function _revealAs(address who, uint256 id) internal {
        skip(1);
        vm.prank(who);
        staking.revealChallenge(id, EVIDENCE, SALT, URI);
    }

    function _dispute(uint256 id) internal {
        _commitAs(challenger, id);
        _revealAs(challenger, id);
    }

    function _sign(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev Verdict signatures of the panel seats `a` and `b` (pass b = type(uint256).max for one).
    function _sigs(uint256 id, bool upheld, uint256 a, uint256 b)
        internal
        view
        returns (ISecurityStaking.VerdictSignature[] memory sigs)
    {
        bytes32 digest = staking.hashVerdict(id, upheld);
        sigs = new ISecurityStaking.VerdictSignature[](b == type(uint256).max ? 1 : 2);
        sigs[0] = ISecurityStaking.VerdictSignature(a, _sign(panelKeys[a], digest));
        if (b != type(uint256).max) sigs[1] = ISecurityStaking.VerdictSignature(b, _sign(panelKeys[b], digest));
    }

    function _resolve(uint256 id, bool upheld) internal {
        staking.resolveDispute(id, upheld, panelSigners, panelAgentIds, _sigs(id, upheld, 0, 1));
    }

    function _state(uint256 id) internal view returns (ISecurityStaking.PositionState) {
        return staking.getPosition(id).state;
    }

    function _assertSolvent(MockERC20 token) internal view {
        assertEq(token.balanceOf(address(staking)), staking.totalAccounted(address(token)), "balance == accounted");
    }
}
