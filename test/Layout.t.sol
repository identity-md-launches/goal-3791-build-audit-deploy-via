// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

/// @dev Minimal contract exercising every OpenZeppelin building block the goal's
///      contracts depend on. It exists only to prove the project layout and remappings
///      compile; it is not part of the production system.
contract LayoutProbe is Ownable2Step, ReentrancyGuard, EIP712 {
    using SafeERC20 for IERC20;

    bytes32 private constant _PROBE_TYPEHASH = keccak256("Probe(address signer,uint256 nonce)");

    constructor(address initialOwner) Ownable(initialOwner) EIP712("LayoutProbe", "1") {}

    function hashProbe(address signer, uint256 nonce) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(_PROBE_TYPEHASH, signer, nonce)));
    }

    function verify(address signer, uint256 nonce, bytes calldata signature) external view returns (bool) {
        return SignatureChecker.isValidSignatureNow(signer, hashProbe(signer, nonce), signature);
    }

    function recover(bytes32 digest, bytes calldata signature) external pure returns (address) {
        return ECDSA.recover(digest, signature);
    }

    function guarded() external nonReentrant onlyOwner returns (bool) {
        return true;
    }

    function sweep(IERC20 token, address to, uint256 amount) external onlyOwner nonReentrant {
        token.safeTransfer(to, amount);
    }
}

contract LayoutTest is Test {
    LayoutProbe internal probe;
    address internal owner = makeAddr("owner");

    function setUp() public {
        probe = new LayoutProbe(owner);
    }

    function test_LayoutCompiles() public view {
        assertEq(probe.owner(), owner);
        assertTrue(address(probe).code.length > 0);
    }

    function test_Ownable2StepHandshake() public {
        address next = makeAddr("next");
        vm.prank(owner);
        probe.transferOwnership(next);
        assertEq(probe.owner(), owner);
        assertEq(probe.pendingOwner(), next);
        vm.prank(next);
        probe.acceptOwnership();
        assertEq(probe.owner(), next);
    }

    function test_EIP712SignatureRoundTrip() public {
        (address signer, uint256 key) = makeAddrAndKey("signer");
        bytes32 digest = probe.hashProbe(signer, 7);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        bytes memory sig = abi.encodePacked(r, s, v);
        assertTrue(probe.verify(signer, 7, sig));
        assertEq(probe.recover(digest, sig), signer);
    }

    function testFuzz_EIP712Nonce(uint256 nonce) public {
        (address signer, uint256 key) = makeAddrAndKey("fuzzer");
        bytes32 digest = probe.hashProbe(signer, nonce);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        assertTrue(probe.verify(signer, nonce, abi.encodePacked(r, s, v)));
    }

    function test_OnlyOwnerGuard() public {
        vm.prank(owner);
        assertTrue(probe.guarded());
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        probe.guarded();
    }
}
