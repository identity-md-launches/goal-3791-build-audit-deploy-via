// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IDisputeResolver} from "../../src/interfaces/IDisputeResolver.sol";

/// @notice Settable IDisputeResolver. It validates nothing on purpose, so tests can hand
///         SecurityStaking oversized, duplicated or mismatched panels.
contract MockDisputeResolver is IDisputeResolver {
    address public identityRegistry;
    address public feeRecipient;
    address[] private _signers;
    uint256[] private _agentIds;

    constructor(address identityRegistry_, address feeRecipient_) {
        identityRegistry = identityRegistry_;
        feeRecipient = feeRecipient_;
    }

    function setIdentityRegistry(address identityRegistry_) external {
        identityRegistry = identityRegistry_;
    }

    function setFeeRecipient(address feeRecipient_) external {
        feeRecipient = feeRecipient_;
    }

    function setPanel(address[] calldata signers, uint256[] calldata agentIds) external {
        _signers = signers;
        _agentIds = agentIds;
    }

    function panelSize() external view returns (uint256) {
        return _signers.length;
    }

    function getPanel() external view returns (address[] memory signers, uint256[] memory agentIds) {
        return (_signers, _agentIds);
    }

    function isPanelMember(address signer) external view returns (bool member, uint256 agentId) {
        uint256 n = _signers.length < _agentIds.length ? _signers.length : _agentIds.length;
        for (uint256 i = 0; i < n; ++i) {
            if (_signers[i] == signer) return (true, _agentIds[i]);
        }
        return (false, 0);
    }
}
