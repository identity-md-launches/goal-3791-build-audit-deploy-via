// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {ModelHubSpec} from "../../src/interfaces/ModelHubSpec.sol";
import {IModelRegistry} from "../../src/interfaces/IModelRegistry.sol";
import {ISecurityStaking} from "../../src/interfaces/ISecurityStaking.sol";
import {IAgentReputationAdapter} from "../../src/interfaces/IAgentReputationAdapter.sol";
import {IDisputeResolver} from "../../src/interfaces/IDisputeResolver.sol";
import {IERC8004Identity} from "../../src/interfaces/IERC8004Identity.sol";
import {IERC8004Reputation} from "../../src/interfaces/IERC8004Reputation.sol";

import {MockERC20, MockFeeOnTransferERC20} from "../mocks/MockERC20.sol";
import {MockERC1271Wallet} from "../mocks/MockERC1271Wallet.sol";
import {MockModelRegistry} from "../mocks/MockModelRegistry.sol";
import {MockDisputeResolver} from "../mocks/MockDisputeResolver.sol";
import {MockERC8004Identity} from "../mocks/MockERC8004Identity.sol";
import {MockERC8004Reputation} from "../mocks/MockERC8004Reputation.sol";

/// @dev External entry points for the library, so reverts and calldata inputs can be tested.
contract SpecHarness {
    function isValidSlug(string calldata slug) external pure returns (bool) {
        return ModelHubSpec.isValidSlug(slug);
    }

    function toTokenUnits(uint256 amount6, uint8 decimals) external pure returns (uint256) {
        return ModelHubSpec.toTokenUnits(amount6, decimals);
    }

    function isValidPanel(address[] calldata signers, uint256[] calldata agentIds) external pure returns (bool) {
        return ModelHubSpec.isValidPanel(signers, agentIds);
    }
}

/// @dev OpenZeppelin's own EIP-712 domain, to cross-check the library's separator and digest.
contract DomainProbe is EIP712 {
    constructor(string memory name, string memory version) EIP712(name, version) {}

    function separator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function digest(bytes32 structHash) external view returns (bytes32) {
        return _hashTypedDataV4(structHash);
    }
}

contract SpecTest is Test {
    uint256 internal constant SEPOLIA = 11155111;

    SpecHarness internal h;
    DomainProbe internal registryDomain;
    DomainProbe internal stakingDomain;

    function setUp() public {
        vm.chainId(SEPOLIA);
        h = new SpecHarness();
        registryDomain = new DomainProbe(ModelHubSpec.REGISTRY_NAME, ModelHubSpec.REGISTRY_VERSION);
        stakingDomain = new DomainProbe(ModelHubSpec.STAKING_NAME, ModelHubSpec.STAKING_VERSION);
    }

    function _sign(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    // ------------------------------------------------------------------
    // EIP-712 type hashes: literals computed independently with `cast keccak`
    // ------------------------------------------------------------------

    function test_TypeHashVectors() public pure {
        assertEq(
            ModelHubSpec.EIP712_DOMAIN_TYPEHASH, 0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f
        );
        assertEq(ModelHubSpec.PUSH_COMMIT_TYPEHASH, 0x8be64f1916f497dc9a6ff4ba381dc5f9b43f0f256dd018692a76fa65894b69ae);
        assertEq(ModelHubSpec.MODEL_COMMIT_TYPEHASH, 0x2394d5e9599cdb9f9c0819834a839466a50260f5b9b95f1e9828d19488b533fc);
        assertEq(
            ModelHubSpec.DISPUTE_VERDICT_TYPEHASH, 0x44908fba1f0bc5fe304fed3c9ff62e558a5e132dded52b5e928e5288efd044a3
        );
        assertEq(
            ModelHubSpec.CHALLENGE_COMMITMENT_TYPEHASH,
            0x54e326f0432f7d8d5f33d3be0f6e7d143e0e7263c4ce4dbf57fd3d8e6ef94d27
        );
    }

    function test_DomainSeparatorMatchesOpenZeppelin() public view {
        assertEq(
            ModelHubSpec.domainSeparator("ModelRegistry", "1", SEPOLIA, address(registryDomain)),
            registryDomain.separator()
        );
        assertEq(
            ModelHubSpec.domainSeparator("SecurityStaking", "1", SEPOLIA, address(stakingDomain)),
            stakingDomain.separator()
        );
        assertTrue(registryDomain.separator() != stakingDomain.separator());
        bytes32 structHash = keccak256("struct");
        assertEq(ModelHubSpec.typedDataHash(registryDomain.separator(), structHash), registryDomain.digest(structHash));
    }

    function test_DomainSeparatorBindsChainAndContract() public view {
        bytes32 here = ModelHubSpec.domainSeparator("ModelRegistry", "1", SEPOLIA, address(registryDomain));
        assertTrue(here != ModelHubSpec.domainSeparator("ModelRegistry", "1", 1, address(registryDomain)));
        assertTrue(here != ModelHubSpec.domainSeparator("ModelRegistry", "1", SEPOLIA, address(stakingDomain)));
        assertTrue(here != ModelHubSpec.domainSeparator("ModelRegistry", "2", SEPOLIA, address(registryDomain)));
    }

    // ------------------------------------------------------------------
    // Registry: slugs, repo ids, lineage rule, content bounds
    // ------------------------------------------------------------------

    function test_RepoIdVector() public pure {
        assertEq(
            ModelHubSpec.repoId("org/model-7b.q4_k"), 0xb8a6a687eff8d64b17494ad24a13df0cc6c3fd8a8bba43ba75bcbce9e0fe72bf
        );
        assertTrue(ModelHubSpec.repoId("org/model") != ModelHubSpec.repoId("org/model2"));
    }

    function test_SlugAccepted() public view {
        assertTrue(h.isValidSlug("abc"));
        assertTrue(h.isValidSlug("org/model-7b.q4_k"));
        assertTrue(h.isValidSlug("0x0"));
        assertTrue(h.isValidSlug("a--b"));
        assertTrue(h.isValidSlug(_repeat("a", 96)));
    }

    function test_SlugRejected() public view {
        assertFalse(h.isValidSlug(""));
        assertFalse(h.isValidSlug("ab")); // too short
        assertFalse(h.isValidSlug(_repeat("a", 97))); // too long
        assertFalse(h.isValidSlug("Org/model")); // upper case
        assertFalse(h.isValidSlug("org model")); // space
        assertFalse(h.isValidSlug("-org")); // separator first
        assertFalse(h.isValidSlug("org/")); // separator last
        assertFalse(h.isValidSlug(".hidden"));
        assertFalse(h.isValidSlug("org:model"));
        assertFalse(h.isValidSlug(unicode"modèle"));
        assertFalse(h.isValidSlug(string(abi.encodePacked("ab", bytes1(0x00), "cd"))));
    }

    bytes internal constant ALPHABET = "abcdefghijklmnopqrstuvwxyz0123456789-_./";

    function _validSlug(uint256 seed, uint256 len) internal pure returns (bytes memory b) {
        len = bound(len, ModelHubSpec.MIN_SLUG_LENGTH, ModelHubSpec.MAX_SLUG_LENGTH);
        b = new bytes(len);
        for (uint256 i = 0; i < len; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            b[i] = ALPHABET[(i == 0 || i == len - 1) ? r % 36 : r % ALPHABET.length];
        }
    }

    function testFuzz_GeneratedSlugIsValid(uint256 seed, uint256 len) public view {
        bytes memory b = _validSlug(seed, len);
        assertTrue(h.isValidSlug(string(b)));
        assertEq(ModelHubSpec.repoId(string(b)), keccak256(b));
    }

    function testFuzz_ForeignByteMakesSlugInvalid(uint256 seed, uint256 len, uint256 pos, uint8 raw) public view {
        bytes1 c = bytes1(raw);
        bool allowed =
            (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39) || c == 0x2d || c == 0x5f || c == 0x2e || c == 0x2f;
        vm.assume(!allowed);
        bytes memory b = _validSlug(seed, len);
        b[bound(pos, 0, b.length - 1)] = c;
        assertFalse(h.isValidSlug(string(b)));
    }

    function testFuzz_SlugLengthBounds(uint256 len) public view {
        len = bound(len, 0, 200);
        bool expected = len >= 3 && len <= 96;
        assertEq(h.isValidSlug(_repeat("a", len)), expected);
    }

    function test_RelationBaseRule() public pure {
        bytes32 base = keccak256("base");
        assertTrue(ModelHubSpec.relationAllowsBase(uint8(IModelRegistry.ModelRelation.BASE), bytes32(0)));
        assertFalse(ModelHubSpec.relationAllowsBase(uint8(IModelRegistry.ModelRelation.BASE), base));
        for (uint8 r = 1; r <= 4; ++r) {
            assertTrue(ModelHubSpec.relationAllowsBase(r, base));
            assertFalse(ModelHubSpec.relationAllowsBase(r, bytes32(0)));
        }
        assertEq(uint8(IModelRegistry.ModelRelation.FINETUNE), 1);
        assertEq(uint8(IModelRegistry.ModelRelation.QUANTIZED), 2);
        assertEq(uint8(IModelRegistry.ModelRelation.ADAPTER), 3);
        assertEq(uint8(IModelRegistry.ModelRelation.MERGE), 4);
        assertEq(uint8(type(IModelRegistry.ModelRelation).max), 4);
    }

    function test_ContentBounds() public pure {
        assertFalse(ModelHubSpec.isValidManifestCID(""));
        assertTrue(ModelHubSpec.isValidManifestCID("bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"));
        assertTrue(ModelHubSpec.isValidManifestCID(_repeat("b", 128)));
        assertFalse(ModelHubSpec.isValidManifestCID(_repeat("b", 129)));
        assertTrue(ModelHubSpec.isValidChangelogURI(""));
        assertTrue(ModelHubSpec.isValidChangelogURI(_repeat("u", 256)));
        assertFalse(ModelHubSpec.isValidChangelogURI(_repeat("u", 257)));
    }

    function test_CommitHashBindsEveryField() public view {
        bytes32 repo = ModelHubSpec.repoId("org/model");
        address reg = address(registryDomain);
        bytes32 a = ModelHubSpec.commitHash(SEPOLIA, reg, repo, bytes32(0), 0, "cid-1", "log-1");
        assertEq(a, ModelHubSpec.commitHash(SEPOLIA, reg, repo, bytes32(0), 0, "cid-1", "log-1"));
        assertTrue(a != ModelHubSpec.commitHash(1, reg, repo, bytes32(0), 0, "cid-1", "log-1"));
        assertTrue(a != ModelHubSpec.commitHash(SEPOLIA, address(h), repo, bytes32(0), 0, "cid-1", "log-1"));
        assertTrue(a != ModelHubSpec.commitHash(SEPOLIA, reg, keccak256("x"), bytes32(0), 0, "cid-1", "log-1"));
        assertTrue(a != ModelHubSpec.commitHash(SEPOLIA, reg, repo, a, 0, "cid-1", "log-1"));
        assertTrue(a != ModelHubSpec.commitHash(SEPOLIA, reg, repo, bytes32(0), 1, "cid-1", "log-1"));
        assertTrue(a != ModelHubSpec.commitHash(SEPOLIA, reg, repo, bytes32(0), 0, "cid-2", "log-1"));
        assertTrue(a != ModelHubSpec.commitHash(SEPOLIA, reg, repo, bytes32(0), 0, "cid-1", "log-2"));
        // The two strings are hashed separately, so moving bytes between them changes the hash.
        assertTrue(
            ModelHubSpec.commitHash(SEPOLIA, reg, repo, bytes32(0), 0, "ab", "c")
                != ModelHubSpec.commitHash(SEPOLIA, reg, repo, bytes32(0), 0, "a", "bc")
        );
    }

    // ------------------------------------------------------------------
    // Registry: signed pushes (EOA and ERC-1271)
    // ------------------------------------------------------------------

    function _pushDigest(address signer, uint256 nonce, uint256 deadline, uint64 epoch, string memory cid)
        internal
        view
        returns (bytes32)
    {
        bytes32 structHash = ModelHubSpec.pushCommitStructHash(
            ModelHubSpec.repoId("org/model"), bytes32(0), cid, "ipfs://changelog", signer, nonce, deadline, epoch
        );
        return ModelHubSpec.typedDataHash(registryDomain.separator(), structHash);
    }

    function test_PushCommitSignature_EOA() public {
        (address maintainer, uint256 key) = makeAddrAndKey("maintainer");
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = _pushDigest(maintainer, 0, deadline, 1, "cid-1");
        bytes memory sig = _sign(key, digest);
        assertTrue(SignatureChecker.isValidSignatureNow(maintainer, digest, sig));

        // The same signature authorises nothing else.
        assertFalse(
            SignatureChecker.isValidSignatureNow(maintainer, _pushDigest(maintainer, 1, deadline, 1, "cid-1"), sig)
        );
        assertFalse(
            SignatureChecker.isValidSignatureNow(maintainer, _pushDigest(maintainer, 0, deadline + 1, 1, "cid-1"), sig)
        );
        assertFalse(
            SignatureChecker.isValidSignatureNow(maintainer, _pushDigest(maintainer, 0, deadline, 2, "cid-1"), sig)
        );
        assertFalse(
            SignatureChecker.isValidSignatureNow(maintainer, _pushDigest(maintainer, 0, deadline, 1, "cid-2"), sig)
        );
        // Nor is it another account's signature.
        assertFalse(SignatureChecker.isValidSignatureNow(makeAddr("other"), digest, sig));
        // Nor does it carry over to another deployment or chain.
        bytes32 structHash = ModelHubSpec.pushCommitStructHash(
            ModelHubSpec.repoId("org/model"), bytes32(0), "cid-1", "ipfs://changelog", maintainer, 0, deadline, 1
        );
        bytes32 elsewhere = ModelHubSpec.typedDataHash(
            ModelHubSpec.domainSeparator("ModelRegistry", "1", 1, address(registryDomain)), structHash
        );
        assertFalse(SignatureChecker.isValidSignatureNow(maintainer, elsewhere, sig));
    }

    function test_PushCommitSignature_ERC1271Wallet() public {
        (address key1Addr, uint256 key1) = makeAddrAndKey("wallet-key-1");
        (address key2Addr, uint256 key2) = makeAddrAndKey("wallet-key-2");
        MockERC1271Wallet wallet = new MockERC1271Wallet(key1Addr);
        bytes32 digest = _pushDigest(address(wallet), 0, block.timestamp + 1 hours, 1, "cid-1");

        bytes memory sig1 = _sign(key1, digest);
        assertTrue(SignatureChecker.isValidSignatureNow(address(wallet), digest, sig1));
        assertFalse(SignatureChecker.isValidSignatureNow(address(wallet), digest, _sign(key2, digest)));
        assertFalse(SignatureChecker.isValidSignatureNow(address(wallet), digest, hex"1234"));

        // The wallet keeps its address and changes how it verifies: old signatures stop working.
        vm.prank(key1Addr);
        wallet.rotateSigner(key2Addr);
        assertFalse(SignatureChecker.isValidSignatureNow(address(wallet), digest, sig1));
        assertTrue(SignatureChecker.isValidSignatureNow(address(wallet), digest, _sign(key2, digest)));

        vm.expectRevert("MockERC1271Wallet: not signer");
        vm.prank(key1Addr);
        wallet.rotateSigner(key1Addr);
    }

    function testFuzz_PushCommitDigestBindsNonceAndEpoch(uint256 nonce, uint64 epoch, uint256 deadline) public {
        (address signer, uint256 key) = makeAddrAndKey("fuzz-signer");
        bytes32 digest = _pushDigest(signer, nonce, deadline, epoch, "cid");
        bytes memory sig = _sign(key, digest);
        assertTrue(SignatureChecker.isValidSignatureNow(signer, digest, sig));
        unchecked {
            assertFalse(
                SignatureChecker.isValidSignatureNow(
                    signer, _pushDigest(signer, nonce + 1, deadline, epoch, "cid"), sig
                )
            );
            assertFalse(
                SignatureChecker.isValidSignatureNow(
                    signer, _pushDigest(signer, nonce, deadline, epoch + 1, "cid"), sig
                )
            );
        }
    }

    // ------------------------------------------------------------------
    // Staking: economics
    // ------------------------------------------------------------------

    function test_SlashSplitVectors() public pure {
        (uint256 w, uint256 t, uint256 f) = ModelHubSpec.slashSplit(100e6);
        assertEq(w, 70e6);
        assertEq(t, 20e6);
        assertEq(f, 10e6);
        (w, t, f) = ModelHubSpec.slashSplit(7); // dust goes to the dispute fee
        assertEq(w, 4);
        assertEq(t, 1);
        assertEq(f, 2);
        (w, t, f) = ModelHubSpec.slashSplit(0);
        assertEq(w + t + f, 0);
        assertEq(
            ModelHubSpec.SLASH_WHISTLEBLOWER_BPS + ModelHubSpec.SLASH_TREASURY_BPS + ModelHubSpec.SLASH_DISPUTE_FEE_BPS,
            ModelHubSpec.BPS
        );
    }

    function testFuzz_SlashSplitConserves(uint256 amount) public pure {
        amount = bound(amount, 0, type(uint256).max / 10_000);
        (uint256 w, uint256 t, uint256 f) = ModelHubSpec.slashSplit(amount);
        assertEq(w + t + f, amount, "conservation");
        assertEq(w, amount * 7000 / 10_000);
        assertEq(t, amount * 2000 / 10_000);
        // The fee is the exact 10% share plus at most two units of rounding dust.
        assertGe(f, amount * 1000 / 10_000);
        assertLe(f, amount * 1000 / 10_000 + 2);
    }

    function testFuzz_RejectedBondSplitConserves(uint256 bond) public pure {
        bond = bound(bond, 0, type(uint256).max / 10_000);
        (uint256 t, uint256 f) = ModelHubSpec.rejectedBondSplit(bond);
        assertEq(t + f, bond);
        assertEq(f, bond / 10);
    }

    function test_ChallengeBondAndBountyFee() public pure {
        assertEq(ModelHubSpec.challengeBond(100e6), 10e6);
        assertEq(ModelHubSpec.challengeBond(ModelHubSpec.MIN_MIN_STAKE), 1e6);
        assertEq(ModelHubSpec.bountyFee(1000e6, 500), 50e6);
        assertEq(ModelHubSpec.bountyFee(1000e6, 0), 0);
        assertEq(ModelHubSpec.bountyFee(1000e6, 1500), 150e6);
    }

    function testFuzz_BountyFeeNeverExceedsCap(uint256 gross, uint256 feeBps) public pure {
        gross = bound(gross, 0, type(uint128).max);
        feeBps = bound(feeBps, 0, ModelHubSpec.MAX_BOUNTY_FEE_BPS);
        uint256 fee = ModelHubSpec.bountyFee(gross, feeBps);
        assertLe(fee * 10_000, gross * 1500);
        assertLe(fee, gross);
    }

    function test_TokenNormalization() public {
        assertEq(h.toTokenUnits(10e6, 6), 10e6);
        assertEq(h.toTokenUnits(10e6, 8), 10e8);
        assertEq(h.toTokenUnits(10e6, 18), 10e18);
        assertEq(h.toTokenUnits(1, 18), 1e12);
        vm.expectRevert(bytes("decimals"));
        h.toTokenUnits(10e6, 5);
        vm.expectRevert(bytes("decimals"));
        h.toTokenUnits(10e6, 19);
    }

    function testFuzz_TokenNormalizationIsWholeUnitPreserving(uint256 units, uint8 decimals) public view {
        units = bound(units, 10, 1_000_000);
        decimals = uint8(bound(decimals, 6, 18));
        assertEq(h.toTokenUnits(units * 1e6, decimals), units * 10 ** decimals);
    }

    function test_ParameterBounds() public pure {
        assertFalse(ModelHubSpec.isValidMinStake(10e6 - 1));
        assertTrue(ModelHubSpec.isValidMinStake(10e6));
        assertTrue(ModelHubSpec.isValidMinStake(1_000_000e6));
        assertFalse(ModelHubSpec.isValidMinStake(1_000_000e6 + 1));
        assertFalse(ModelHubSpec.isValidChallengePeriod(1 days - 1));
        assertTrue(ModelHubSpec.isValidChallengePeriod(1 days));
        assertTrue(ModelHubSpec.isValidChallengePeriod(14 days));
        assertFalse(ModelHubSpec.isValidChallengePeriod(14 days + 1));
        assertTrue(ModelHubSpec.isValidBountyFee(0));
        assertTrue(ModelHubSpec.isValidBountyFee(1500));
        assertFalse(ModelHubSpec.isValidBountyFee(1501));
        // The initial economics are inside their own bounds.
        assertTrue(ModelHubSpec.isValidMinStake(ModelHubSpec.INITIAL_MIN_STAKE));
        assertTrue(ModelHubSpec.isValidChallengePeriod(ModelHubSpec.INITIAL_CHALLENGE_PERIOD));
        assertTrue(ModelHubSpec.isValidBountyFee(ModelHubSpec.INITIAL_BOUNTY_FEE_BPS));
        assertEq(ModelHubSpec.INITIAL_MIN_STAKE, 100e6);
        assertEq(ModelHubSpec.INITIAL_CHALLENGE_PERIOD, 7 days);
        assertEq(ModelHubSpec.INITIAL_BOUNTY_FEE_BPS, 500);
        assertEq(ModelHubSpec.REVEAL_WINDOW, 1 days);
        assertEq(ModelHubSpec.ORACLE_TIMEOUT, 14 days);
    }

    function test_ThresholdRule() public pure {
        assertTrue(ModelHubSpec.isValidThreshold(1, 1));
        assertFalse(ModelHubSpec.isValidThreshold(0, 1));
        assertFalse(ModelHubSpec.isValidThreshold(1, 2)); // not a strict majority
        assertTrue(ModelHubSpec.isValidThreshold(2, 3));
        assertTrue(ModelHubSpec.isValidThreshold(3, 3));
        assertFalse(ModelHubSpec.isValidThreshold(4, 3));
        assertFalse(ModelHubSpec.isValidThreshold(1, 0));
        assertTrue(ModelHubSpec.isValidThreshold(9, 16));
        assertFalse(ModelHubSpec.isValidThreshold(8, 16));
        assertFalse(ModelHubSpec.isValidThreshold(9, 17));
    }

    function testFuzz_TwoVerdictsCannotBothReachThreshold(uint256 n, uint256 m) public pure {
        m = bound(m, 1, 16);
        n = bound(n, 1, m);
        vm.assume(ModelHubSpec.isValidThreshold(n, m));
        // Two disjoint signer sets of size n do not fit in a panel of m.
        assertGt(2 * n, m);
    }

    // ------------------------------------------------------------------
    // Staking: panel, commitment and verdict vectors
    // ------------------------------------------------------------------

    function _panel(uint256 n)
        internal
        returns (address[] memory signers, uint256[] memory ids, uint256[] memory keys)
    {
        signers = new address[](n);
        ids = new uint256[](n);
        keys = new uint256[](n);
        for (uint256 i = 0; i < n; ++i) {
            (signers[i], keys[i]) = makeAddrAndKey(string(abi.encodePacked("panel-", vm.toString(i))));
            ids[i] = i + 1;
        }
    }

    function test_PanelValidity() public {
        (address[] memory signers, uint256[] memory ids,) = _panel(3);
        assertTrue(h.isValidPanel(signers, ids));

        address keep = signers[2];
        signers[2] = signers[0]; // duplicate signer
        assertFalse(h.isValidPanel(signers, ids));
        signers[2] = address(0); // zero signer
        assertFalse(h.isValidPanel(signers, ids));
        signers[2] = keep;
        ids[2] = ids[0]; // duplicate agent identity behind two signers
        assertFalse(h.isValidPanel(signers, ids));
        ids[2] = 3;

        assertFalse(h.isValidPanel(signers, new uint256[](2))); // length mismatch
        assertFalse(h.isValidPanel(new address[](0), new uint256[](0))); // empty
        (address[] memory big, uint256[] memory bigIds,) = _panel(17);
        assertFalse(h.isValidPanel(big, bigIds)); // over the bound
        (big, bigIds,) = _panel(16);
        assertTrue(h.isValidPanel(big, bigIds));
    }

    function test_PanelHashBindsOrderRegistryAndMembers() public {
        (address[] memory signers, uint256[] memory ids,) = _panel(3);
        address idReg = address(0xA11CE);
        bytes32 a = ModelHubSpec.panelHash(idReg, signers, ids);
        assertEq(a, keccak256(abi.encode(idReg, signers, ids)));
        assertTrue(a != ModelHubSpec.panelHash(address(0xB0B), signers, ids));
        (signers[0], signers[1]) = (signers[1], signers[0]);
        assertTrue(a != ModelHubSpec.panelHash(idReg, signers, ids));
        (signers[0], signers[1]) = (signers[1], signers[0]);
        ids[2] = 99;
        assertTrue(a != ModelHubSpec.panelHash(idReg, signers, ids));
    }

    function test_ChallengeCommitmentBinding() public {
        address staking = address(stakingDomain);
        address challenger = makeAddr("challenger");
        bytes32 evidence = keccak256("evidence");
        bytes32 salt = keccak256("salt");
        bytes32 c = ModelHubSpec.challengeCommitment(SEPOLIA, staking, 7, 1, challenger, evidence, salt);
        assertEq(c, ModelHubSpec.challengeCommitment(SEPOLIA, staking, 7, 1, challenger, evidence, salt));
        // A copied commitment is useless to anyone else, on any other position, round or contract.
        assertTrue(c != ModelHubSpec.challengeCommitment(SEPOLIA, staking, 7, 1, makeAddr("copycat"), evidence, salt));
        assertTrue(c != ModelHubSpec.challengeCommitment(SEPOLIA, staking, 8, 1, challenger, evidence, salt));
        assertTrue(c != ModelHubSpec.challengeCommitment(SEPOLIA, staking, 7, 2, challenger, evidence, salt));
        assertTrue(c != ModelHubSpec.challengeCommitment(SEPOLIA, address(h), 7, 1, challenger, evidence, salt));
        assertTrue(c != ModelHubSpec.challengeCommitment(1, staking, 7, 1, challenger, evidence, salt));
        assertTrue(c != ModelHubSpec.challengeCommitment(SEPOLIA, staking, 7, 1, challenger, keccak256("other"), salt));
        assertTrue(c != ModelHubSpec.challengeCommitment(SEPOLIA, staking, 7, 1, challenger, evidence, bytes32(0)));
    }

    struct Dispute {
        uint256 positionId;
        bytes32 commitHash;
        address auditor;
        address challenger;
        bytes32 evidenceHash;
        uint32 round;
        bytes32 panelHash;
    }

    function _verdictDigest(Dispute memory d, bool upheld) internal view returns (bytes32) {
        return ModelHubSpec.typedDataHash(
            stakingDomain.separator(),
            ModelHubSpec.verdictStructHash(
                d.positionId, d.commitHash, d.auditor, d.challenger, d.evidenceHash, d.round, upheld, d.panelHash
            )
        );
    }

    function test_VerdictSignatures_TwoOfThree() public {
        (address[] memory signers, uint256[] memory ids, uint256[] memory keys) = _panel(3);
        Dispute memory d = Dispute({
            positionId: 1,
            commitHash: keccak256("commit"),
            auditor: makeAddr("auditor"),
            challenger: makeAddr("challenger"),
            evidenceHash: keccak256("evidence"),
            round: 1,
            panelHash: ModelHubSpec.panelHash(address(0xA11CE), signers, ids)
        });
        bytes32 upheld = _verdictDigest(d, true);
        bytes32 rejected = _verdictDigest(d, false);
        assertTrue(upheld != rejected);

        bytes memory s0 = _sign(keys[0], upheld);
        bytes memory s1 = _sign(keys[1], upheld);
        assertTrue(SignatureChecker.isValidSignatureNow(signers[0], upheld, s0));
        assertTrue(SignatureChecker.isValidSignatureNow(signers[1], upheld, s1));
        // A signature for "upheld" is not a signature for "rejected".
        assertFalse(SignatureChecker.isValidSignatureNow(signers[0], rejected, s0));
        // One member's signature does not count for another seat.
        assertFalse(SignatureChecker.isValidSignatureNow(signers[1], upheld, s0));
        assertFalse(SignatureChecker.isValidSignatureNow(signers[2], upheld, s1));

        // A verdict does not replay onto the next round, another position or another panel.
        d.round = 2;
        assertFalse(SignatureChecker.isValidSignatureNow(signers[0], _verdictDigest(d, true), s0));
        d.round = 1;
        d.positionId = 2;
        assertFalse(SignatureChecker.isValidSignatureNow(signers[0], _verdictDigest(d, true), s0));
        d.positionId = 1;
        d.panelHash = keccak256("other panel");
        assertFalse(SignatureChecker.isValidSignatureNow(signers[0], _verdictDigest(d, true), s0));
    }

    // ------------------------------------------------------------------
    // ABI vectors: selectors and event topics against literal signatures
    // ------------------------------------------------------------------

    function test_ModelRegistrySelectors() public pure {
        assertEq(IModelRegistry.createRepo.selector, bytes4(keccak256("createRepo(string,bytes32,uint8)")));
        assertEq(IModelRegistry.pushCommit.selector, bytes4(keccak256("pushCommit(bytes32,bytes32,string,string)")));
        assertEq(
            IModelRegistry.pushCommitBySig.selector,
            bytes4(keccak256("pushCommitBySig(bytes32,bytes32,string,string,address,uint256,bytes)"))
        );
        assertEq(
            IModelRegistry.transferRepoOwnership.selector, bytes4(keccak256("transferRepoOwnership(bytes32,address)"))
        );
        assertEq(IModelRegistry.acceptRepoOwnership.selector, bytes4(keccak256("acceptRepoOwnership(bytes32)")));
        assertEq(IModelRegistry.setMaintainer.selector, bytes4(keccak256("setMaintainer(bytes32,address)")));
        assertEq(IModelRegistry.commitExists.selector, bytes4(keccak256("commitExists(bytes32)")));
        assertEq(IModelRegistry.repoOfCommit.selector, bytes4(keccak256("repoOfCommit(bytes32)")));
        assertEq(IModelRegistry.RepoCreated.selector, keccak256("RepoCreated(bytes32,address,bytes32,uint8,string)"));
        assertEq(
            IModelRegistry.CommitPushed.selector,
            keccak256("CommitPushed(bytes32,bytes32,bytes32,address,uint64,uint64,string,string)")
        );
        assertEq(IModelRegistry.ParentMismatch.selector, bytes4(keccak256("ParentMismatch(bytes32,bytes32,bytes32)")));
    }

    function test_SecurityStakingSelectors() public pure {
        assertEq(ISecurityStaking.stake.selector, bytes4(keccak256("stake(bytes32,address,uint256)")));
        assertEq(ISecurityStaking.fundBounty.selector, bytes4(keccak256("fundBounty(bytes32,address,uint256)")));
        assertEq(ISecurityStaking.commitChallenge.selector, bytes4(keccak256("commitChallenge(uint256,bytes32)")));
        assertEq(
            ISecurityStaking.revealChallenge.selector,
            bytes4(keccak256("revealChallenge(uint256,bytes32,bytes32,string)"))
        );
        assertEq(
            ISecurityStaking.resolveDispute.selector,
            bytes4(keccak256("resolveDispute(uint256,bool,address[],uint256[],(uint256,bytes)[])"))
        );
        assertEq(ISecurityStaking.exitOracleTimeout.selector, bytes4(keccak256("exitOracleTimeout(uint256)")));
        assertEq(ISecurityStaking.setTreasury.selector, bytes4(keccak256("setTreasury(address)")));
        assertEq(ISecurityStaking.addSupportedStablecoin.selector, bytes4(keccak256("addSupportedStablecoin(address)")));
        assertEq(ISecurityStaking.setDisputeResolver.selector, bytes4(keccak256("setDisputeResolver(address,uint256)")));
        assertEq(
            ISecurityStaking.tuneEconomicParams.selector,
            bytes4(keccak256("tuneEconomicParams(uint256,uint256,uint256)"))
        );
        assertEq(uint8(type(ISecurityStaking.PositionState).max), 6);
        assertEq(uint8(ISecurityStaking.PositionState.NONE), 0);
    }

    function test_ERC8004Selectors() public pure {
        assertEq(
            IERC8004Reputation.giveFeedback.selector,
            bytes4(keccak256("giveFeedback(uint256,int128,uint8,string,string,string,string,bytes32)"))
        );
        assertEq(IERC8004Reputation.getIdentityRegistry.selector, bytes4(keccak256("getIdentityRegistry()")));
        assertEq(IERC8004Reputation.getLastIndex.selector, bytes4(keccak256("getLastIndex(uint256,address)")));
        assertEq(IERC8004Reputation.revokeFeedback.selector, bytes4(keccak256("revokeFeedback(uint256,uint64)")));
        assertEq(IERC8004Reputation.readFeedback.selector, bytes4(keccak256("readFeedback(uint256,address,uint64)")));
        assertEq(
            IERC8004Reputation.NewFeedback.selector,
            keccak256("NewFeedback(uint256,address,uint64,int128,uint8,string,string,string,string,string,bytes32)")
        );
        assertEq(IERC8004Identity.getAgentWallet.selector, bytes4(keccak256("getAgentWallet(uint256)")));
        assertEq(
            IERC8004Identity.setAgentWallet.selector, bytes4(keccak256("setAgentWallet(uint256,address,uint256,bytes)"))
        );
        assertEq(IERC8004Identity.setMetadata.selector, bytes4(keccak256("setMetadata(uint256,string,bytes)")));
        assertEq(IERC8004Identity.Registered.selector, keccak256("Registered(uint256,string,address)"));
        assertEq(IERC8004Identity.MetadataSet.selector, keccak256("MetadataSet(uint256,string,string,bytes)"));
        assertEq(IDisputeResolver.getPanel.selector, bytes4(keccak256("getPanel()")));
        assertEq(
            IAgentReputationAdapter.submitBenchmark.selector,
            bytes4(
                keccak256(
                    "submitBenchmark((address,address,uint256,uint256,bytes32,int128,uint8,bytes32,string,string))"
                )
            )
        );
        assertEq(
            IAgentReputationAdapter.attest.selector,
            bytes4(keccak256("attest(address,uint256,bytes32,bytes32,bytes32,string)"))
        );
    }

    // ------------------------------------------------------------------
    // Mocks: ERC-8004 identity
    // ------------------------------------------------------------------

    function test_Identity_RegisterOverloadsAndAuthority() public {
        MockERC8004Identity identity = new MockERC8004Identity();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        vm.expectEmit(true, true, true, true, address(identity));
        emit IERC8004Identity.Registered(1, "ipfs://agent-1", alice);
        vm.prank(alice);
        uint256 a1 = identity.register("ipfs://agent-1");
        assertEq(a1, 1);
        assertEq(identity.ownerOf(a1), alice);
        assertEq(identity.getAgentWallet(a1), alice);
        assertEq(identity.tokenURI(a1), "ipfs://agent-1");

        // The three overloads are reachable by their standard signatures.
        vm.prank(bob);
        (bool ok, bytes memory ret) = address(identity).call(abi.encodeWithSignature("register()"));
        assertTrue(ok);
        assertEq(abi.decode(ret, (uint256)), 2);
        IERC8004Identity.MetadataEntry[] memory meta = new IERC8004Identity.MetadataEntry[](1);
        meta[0] = IERC8004Identity.MetadataEntry("role", bytes("auditor"));
        vm.prank(bob);
        uint256 a3 = identity.register("ipfs://agent-3", meta);
        assertEq(a3, 3);
        assertEq(identity.getMetadata(a3, "role"), bytes("auditor"));

        assertTrue(identity.supportsInterface(type(IERC721).interfaceId));
        assertTrue(identity.supportsInterface(type(IERC165).interfaceId));

        // Negative cases: unknown agent, stranger writes, reserved key.
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 99));
        identity.ownerOf(99);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, bob, a1));
        vm.prank(bob);
        identity.setAgentURI(a1, "ipfs://hijack");
        vm.expectRevert("MockERC8004Identity: reserved key");
        vm.prank(alice);
        identity.setMetadata(a1, "agentWallet", abi.encodePacked(bob));
        meta[0] = IERC8004Identity.MetadataEntry("agentWallet", abi.encodePacked(bob));
        vm.expectRevert("MockERC8004Identity: reserved key");
        vm.prank(bob);
        identity.register("ipfs://x", meta);
    }

    function test_Identity_AgentWalletProofAndTransferClears() public {
        MockERC8004Identity identity = new MockERC8004Identity();
        address alice = makeAddr("alice");
        (address hot, uint256 hotKey) = makeAddrAndKey("hot-wallet");
        vm.prank(alice);
        uint256 id = identity.register();
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory proof = _sign(hotKey, identity.walletProofDigest(id, hot, deadline));

        // Only the owner may set it, and only with the new wallet's own proof.
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, hot, id));
        vm.prank(hot);
        identity.setAgentWallet(id, hot, deadline, proof);
        vm.expectRevert("MockERC8004Identity: bad wallet proof");
        vm.prank(alice);
        identity.setAgentWallet(id, makeAddr("unproven"), deadline, proof);

        vm.prank(alice);
        identity.setAgentWallet(id, hot, deadline, proof);
        assertEq(identity.getAgentWallet(id), hot);
        assertEq(identity.getMetadata(id, "agentWallet"), abi.encodePacked(hot));

        // An expired proof is refused.
        vm.warp(deadline + 1);
        vm.expectRevert("MockERC8004Identity: expired");
        vm.prank(alice);
        identity.setAgentWallet(id, hot, deadline, proof);

        // Transfer clears the wallet, as the standard requires.
        address carol = makeAddr("carol");
        vm.prank(alice);
        identity.transferFrom(alice, carol, id);
        assertEq(identity.ownerOf(id), carol);
        assertEq(identity.getAgentWallet(id), address(0));
    }

    // ------------------------------------------------------------------
    // Mocks: ERC-8004 reputation
    // ------------------------------------------------------------------

    function test_Reputation_FeedbackRulesAndIndexes() public {
        MockERC8004Identity identity = new MockERC8004Identity();
        MockERC8004Reputation reputation = new MockERC8004Reputation(address(identity));
        assertEq(reputation.getIdentityRegistry(), address(identity));
        address owner = makeAddr("agent-owner");
        address operator = makeAddr("operator");
        address client = makeAddr("client");
        vm.prank(owner);
        uint256 id = identity.register();
        vm.prank(owner);
        identity.setApprovalForAll(operator, true);

        assertEq(reputation.getLastIndex(id, client), 0);

        vm.expectEmit(true, true, true, true, address(reputation));
        emit IERC8004Reputation.NewFeedback(
            id, client, 1, 9150, 2, "model-benchmark", "model-benchmark", "mmlu", "", "ipfs://result", keccak256("r")
        );
        vm.prank(client);
        reputation.giveFeedback(id, 9150, 2, "model-benchmark", "mmlu", "", "ipfs://result", keccak256("r"));
        vm.prank(client);
        reputation.giveFeedback(id, -50, 0, "model-benchmark", "safety", "", "", bytes32(0));
        assertEq(reputation.getLastIndex(id, client), 2);

        {
            (int128 value, uint8 dec, string memory t1, string memory t2, bool revoked) =
                reputation.readFeedback(id, client, 1);
            assertEq(value, 9150);
            assertEq(dec, 2);
            assertEq(t1, "model-benchmark");
            assertEq(t2, "mmlu");
            assertFalse(revoked);
        }

        address[] memory clients = reputation.getClients(id);
        assertEq(clients.length, 1);
        assertEq(clients[0], client);

        {
            (uint64 count, int128 sum,) = reputation.getSummary(id, new address[](0), "", "mmlu");
            assertEq(count, 1);
            assertEq(sum, 9150);
        }

        // Self-feedback by owner or operator, a missing agent and bad decimals are refused.
        vm.expectRevert("MockERC8004Reputation: self-feedback");
        vm.prank(owner);
        reputation.giveFeedback(id, 1, 0, "", "", "", "", bytes32(0));
        vm.expectRevert("MockERC8004Reputation: self-feedback");
        vm.prank(operator);
        reputation.giveFeedback(id, 1, 0, "", "", "", "", bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 404));
        vm.prank(client);
        reputation.giveFeedback(404, 1, 0, "", "", "", "", bytes32(0));
        vm.expectRevert("MockERC8004Reputation: valueDecimals");
        vm.prank(client);
        reputation.giveFeedback(id, 1, 19, "", "", "", "", bytes32(0));

        // Revocation is the client's, once.
        vm.expectRevert("MockERC8004Reputation: no feedback");
        vm.prank(owner);
        reputation.revokeFeedback(id, 1);
        vm.prank(client);
        reputation.revokeFeedback(id, 1);
        {
            (,,,, bool revokedNow) = reputation.readFeedback(id, client, 1);
            assertTrue(revokedNow);
        }
        vm.expectRevert("MockERC8004Reputation: revoked");
        vm.prank(client);
        reputation.revokeFeedback(id, 1);
        {
            (uint64 countAfter,,) = reputation.getSummary(id, clients, "", "");
            assertEq(countAfter, 1);
        }
        {
            (address[] memory cs, uint64[] memory idx,,,,, bool[] memory rev) =
                reputation.readAllFeedback(id, clients, "", "", true);
            assertEq(cs.length, 2);
            assertEq(idx[1], 2);
            assertTrue(rev[0]);
            (cs,,,,,,) = reputation.readAllFeedback(id, clients, "", "", false);
            assertEq(cs.length, 1);
            (cs,,,,,,) = reputation.readAllFeedback(id, new address[](0), "", "mmlu", true);
            assertEq(cs.length, 1);
        }

        vm.prank(owner);
        reputation.appendResponse(id, client, 2, "ipfs://response", bytes32(0));
        assertEq(reputation.getResponseCount(id, client, 2, new address[](0)), 1);
        vm.expectRevert("MockERC8004Reputation: no feedback");
        reputation.appendResponse(id, client, 3, "", bytes32(0));
    }

    // ------------------------------------------------------------------
    // Mocks: resolver, registry view, tokens
    // ------------------------------------------------------------------

    function test_Resolver_PanelRoundTrip() public {
        address fee = makeAddr("fee-recipient");
        MockDisputeResolver resolver = new MockDisputeResolver(address(0xA11CE), fee);
        IDisputeResolver r = IDisputeResolver(address(resolver));
        assertEq(r.panelSize(), 0);
        (address[] memory signers, uint256[] memory ids,) = _panel(3);
        resolver.setPanel(signers, ids);
        assertEq(r.panelSize(), 3);
        (address[] memory gotSigners, uint256[] memory gotIds) = r.getPanel();
        assertEq(
            ModelHubSpec.panelHash(r.identityRegistry(), gotSigners, gotIds),
            ModelHubSpec.panelHash(address(0xA11CE), signers, ids)
        );
        assertTrue(ModelHubSpec.isValidThreshold(2, r.panelSize()));
        (bool member, uint256 agentId) = r.isPanelMember(signers[1]);
        assertTrue(member);
        assertEq(agentId, 2);
        (member,) = r.isPanelMember(makeAddr("stranger"));
        assertFalse(member);
        assertEq(r.feeRecipient(), fee);

        // The mock passes bad panels through, and the spec rule rejects them.
        signers[1] = signers[0];
        resolver.setPanel(signers, ids);
        (gotSigners, gotIds) = r.getPanel();
        assertFalse(h.isValidPanel(gotSigners, gotIds));
    }

    function test_MockModelRegistry() public {
        MockModelRegistry m = new MockModelRegistry();
        IModelRegistry reg = IModelRegistry(address(m));
        bytes32 commit = keccak256("commit");
        assertFalse(reg.commitExists(commit));
        m.setCommit(commit, ModelHubSpec.repoId("org/model"));
        assertTrue(reg.commitExists(commit));
        assertEq(reg.repoOfCommit(commit), ModelHubSpec.repoId("org/model"));
        assertFalse(reg.commitExists(keccak256("other")));
    }

    function test_MockTokens() public {
        MockERC20 usd6 = new MockERC20("USD Six", "USD6", 6);
        MockERC20 usd18 = new MockERC20("USD Eighteen", "USD18", 18);
        assertEq(usd6.decimals(), 6);
        assertEq(usd18.decimals(), 18);
        assertEq(h.toTokenUnits(ModelHubSpec.MIN_MIN_STAKE, usd6.decimals()), 10e6);
        assertEq(h.toTokenUnits(ModelHubSpec.MIN_MIN_STAKE, usd18.decimals()), 10e18);

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        usd6.mint(alice, 100e6);
        vm.prank(alice);
        usd6.transfer(bob, 40e6);
        assertEq(usd6.balanceOf(bob), 40e6);

        MockFeeOnTransferERC20 fee = new MockFeeOnTransferERC20(6, 100);
        fee.mint(alice, 100e6);
        assertEq(fee.balanceOf(alice), 100e6);
        vm.prank(alice);
        fee.transfer(bob, 100e6);
        assertEq(fee.balanceOf(bob), 99e6); // the recipient is short by the fee
        assertEq(fee.totalSupply(), 99e6);
    }

    function _repeat(string memory c, uint256 n) internal pure returns (string memory) {
        bytes memory out = new bytes(n);
        bytes1 ch = bytes(c)[0];
        for (uint256 i = 0; i < n; ++i) {
            out[i] = ch;
        }
        return string(out);
    }
}
