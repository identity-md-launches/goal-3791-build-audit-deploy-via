// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

/// @title IERC8004Identity
/// @notice ERC-8004 "Trustless Agents" Identity Registry, as an external-call surface.
/// @dev Source: https://eips.ethereum.org/EIPS/eip-8004 (status Draft), file `ERCS/erc-8004.md` of
///      https://github.com/ethereum/ERCs at commit 503591a6e80e6e1affdd6403341e25269141f046
///      (2026-01-25). Signatures are copied from the "Identity Registry" section. The registry is an
///      ERC-721 with the URIStorage extension: `agentId` is the ERC-721 `tokenId`, the agent owner is
///      `ownerOf(agentId)` and operators are ERC-721 approvals, hence the `IERC721` base.
///      `tokenURI(agentId)` (the agentURI) is part of ERC-721 Metadata and is not redeclared here.
interface IERC8004Identity is IERC721 {
    struct MetadataEntry {
        string metadataKey;
        bytes metadataValue;
    }

    event Registered(uint256 indexed agentId, string agentURI, address indexed owner);
    event URIUpdated(uint256 indexed agentId, string newURI, address indexed updatedBy);
    event MetadataSet(
        uint256 indexed agentId, string indexed indexedMetadataKey, string metadataKey, bytes metadataValue
    );

    function register(string calldata agentURI, MetadataEntry[] calldata metadata) external returns (uint256 agentId);

    function register(string calldata agentURI) external returns (uint256 agentId);

    function register() external returns (uint256 agentId);

    function setAgentURI(uint256 agentId, string calldata newURI) external;

    function getMetadata(uint256 agentId, string memory metadataKey) external view returns (bytes memory);

    function setMetadata(uint256 agentId, string memory metadataKey, bytes memory metadataValue) external;

    /// @dev The owner proves control of `newWallet` with an EIP-712 (EOA) or ERC-1271 signature.
    function setAgentWallet(uint256 agentId, address newWallet, uint256 deadline, bytes calldata signature) external;

    /// @dev Initially the owner's address; cleared to the zero address when the agent is transferred.
    function getAgentWallet(uint256 agentId) external view returns (address);

    function unsetAgentWallet(uint256 agentId) external;
}
