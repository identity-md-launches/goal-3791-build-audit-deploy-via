// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IModelRegistry} from "../../src/interfaces/IModelRegistry.sol";

/// @notice ERC-1271 wallet whose answer is scripted, for the paths a well-behaved wallet never
///         takes: wrong magic value, revert, short return data, and "anything goes".
contract ScriptedWallet {
    enum Mode {
        ACCEPT,
        WRONG_MAGIC,
        REVERT,
        SHORT_RETURN,
        EMPTY_RETURN
    }

    Mode public mode;

    function setMode(Mode mode_) external {
        mode = mode_;
    }

    function exec(address target, bytes calldata data) external returns (bytes memory) {
        (bool ok, bytes memory ret) = target.call(data);
        require(ok, "ScriptedWallet: call failed");
        return ret;
    }

    function isValidSignature(bytes32, bytes calldata) external view returns (bytes4) {
        Mode m = mode;
        if (m == Mode.ACCEPT) return 0x1626ba7e;
        if (m == Mode.WRONG_MAGIC) return 0xffffffff;
        if (m == Mode.REVERT) revert("ScriptedWallet: no");
        if (m == Mode.SHORT_RETURN) {
            assembly {
                mstore(0, 0x1626ba7e00000000000000000000000000000000000000000000000000000000)
                return(0, 4)
            }
        }
        assembly {
            return(0, 0)
        }
    }
}

/// @notice ERC-1271 wallet that, while its signature is being checked, tries to call back into
///         the registry with a stored payload (a push, a maintainer change, ...). `isValidSignature`
///         is deliberately not `view`, which is exactly what a hostile wallet would do.
contract ReentrantWallet {
    address public immutable registry;
    bytes public payload;
    /// @dev true: approve the signature whatever the callback did. false: bubble its failure.
    bool public swallow;

    constructor(address registry_) {
        registry = registry_;
    }

    function arm(bytes calldata payload_, bool swallow_) external {
        payload = payload_;
        swallow = swallow_;
    }

    /// @notice The same callback from an ordinary call, to show the payload itself is valid.
    function fire() external returns (bool ok) {
        (ok,) = registry.call(payload);
    }

    function exec(bytes calldata data) external returns (bytes memory) {
        (bool ok, bytes memory ret) = registry.call(data);
        require(ok, "ReentrantWallet: call failed");
        return ret;
    }

    function isValidSignature(bytes32, bytes calldata) external returns (bytes4) {
        // Bounded gas: a state change inside a STATICCALL burns everything it was given.
        (bool ok,) = registry.call{gas: 300_000}(payload);
        if (!ok && !swallow) revert("ReentrantWallet: callback failed");
        return 0x1626ba7e;
    }
}

/// @notice ERC-1271 wallet that approves only when, during the check, the registry still shows
///         the state it expects: used to pin down what a wallet can observe mid-push.
contract ObservingWallet {
    IModelRegistry public immutable registry;
    bytes32 public repoId;
    bytes32 public expectedHead;
    uint256 public expectedNonce;
    uint256 public expectedCount;
    bool public revoked;

    constructor(IModelRegistry registry_) {
        registry = registry_;
    }

    function expect(bytes32 repoId_, bytes32 head, uint256 nonce, uint256 count) external {
        repoId = repoId_;
        expectedHead = head;
        expectedNonce = nonce;
        expectedCount = count;
    }

    /// @notice A wallet-side kill switch: once set, nothing this wallet "signed" is valid.
    function revoke() external {
        revoked = true;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        if (revoked) return 0xffffffff;
        if (signature.length != 32 || abi.decode(signature, (bytes32)) != hash) return 0xffffffff;
        if (
            registry.headOf(repoId) != expectedHead || registry.nonces(repoId, address(this)) != expectedNonce
                || registry.commitCount(repoId) != expectedCount
        ) return 0xffffffff;
        return 0x1626ba7e;
    }
}
