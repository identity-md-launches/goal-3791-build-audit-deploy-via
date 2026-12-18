// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Identity registry whose `ownerOf` attempts to reenter the adapter's `attest` while the
///         adapter still holds it as a `view`-declared external call. Because `IERC721.ownerOf` is
///         `view`, Solidity emits a `STATICCALL` at the adapter's call site regardless of what this
///         contract's own code does, and the EVM propagates the static restriction to every call in
///         the subtree: the inner `.call` below cannot execute `attest`'s `nonReentrant` `SSTORE` and
///         must come back as a failed call, not as a revert of `ownerOf` itself. Used to prove that
///         `isAgentAuthority` cannot be abused as a reentrancy vector even before `nonReentrant` is
///         reached, independent of the modifier.
contract ReentrantIdentityOnOwnerOf {
    address public owner;
    address public target;

    function setOwner(address owner_) external {
        owner = owner_;
    }

    function setTarget(address target_) external {
        target = target_;
    }

    function ownerOf(uint256) external returns (address) {
        (bool ok,) = target.call(
            abi.encodeWithSignature(
                "attest(address,uint256,bytes32,bytes32,bytes32,string)",
                address(this),
                uint256(1),
                bytes32(uint256(1)),
                bytes32(0),
                bytes32(0),
                ""
            )
        );
        require(!ok, "ReentrantIdentityOnOwnerOf: reentrant attest unexpectedly succeeded");
        return owner;
    }

    function getApproved(uint256) external pure returns (address) {
        return address(0);
    }

    function isApprovedForAll(address, address) external pure returns (bool) {
        return false;
    }

    function getAgentWallet(uint256) external view returns (address) {
        return owner;
    }
}
