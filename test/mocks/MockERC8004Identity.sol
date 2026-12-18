// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {IERC8004Identity} from "../../src/interfaces/IERC8004Identity.sol";

/// @notice Test double of an ERC-8004 Identity Registry: an ERC-721 whose token ids are agent
///         ids, starting at 1. It follows the standard's observable rules (the agent wallet starts
///         as the owner, is cleared on transfer, and the `agentWallet` metadata key is reserved).
///         Its wallet-proof digest is a mock format, not the reference registry's EIP-712 type.
contract MockERC8004Identity is ERC721, IERC8004Identity {
    uint256 public lastAgentId;
    mapping(uint256 => string) private _agentURIs;
    mapping(uint256 => address) private _agentWallets;
    mapping(uint256 => mapping(string => bytes)) private _metadata;

    bytes32 private constant RESERVED_KEY_HASH = keccak256("agentWallet");

    constructor() ERC721("Mock ERC-8004 Agents", "AGENT") {}

    function register(string calldata agentURI, MetadataEntry[] calldata metadata) external returns (uint256 agentId) {
        agentId = _register(msg.sender, agentURI);
        for (uint256 i = 0; i < metadata.length; ++i) {
            _setMetadata(agentId, metadata[i].metadataKey, metadata[i].metadataValue);
        }
    }

    function register(string calldata agentURI) external returns (uint256 agentId) {
        return _register(msg.sender, agentURI);
    }

    function register() external returns (uint256 agentId) {
        return _register(msg.sender, "");
    }

    function setAgentURI(uint256 agentId, string calldata newURI) external {
        _checkAuthorized(_requireOwned(agentId), msg.sender, agentId);
        _agentURIs[agentId] = newURI;
        emit URIUpdated(agentId, newURI, msg.sender);
    }

    function tokenURI(uint256 agentId) public view override returns (string memory) {
        _requireOwned(agentId);
        return _agentURIs[agentId];
    }

    function getMetadata(uint256 agentId, string memory metadataKey) external view returns (bytes memory) {
        if (keccak256(bytes(metadataKey)) == RESERVED_KEY_HASH) return abi.encodePacked(_agentWallets[agentId]);
        return _metadata[agentId][metadataKey];
    }

    function setMetadata(uint256 agentId, string memory metadataKey, bytes memory metadataValue) external {
        _checkAuthorized(_requireOwned(agentId), msg.sender, agentId);
        _setMetadata(agentId, metadataKey, metadataValue);
    }

    /// @notice The digest `newWallet` signs (EOA: eth_sign style; contract: ERC-1271) in this mock.
    function walletProofDigest(uint256 agentId, address newWallet, uint256 deadline) public view returns (bytes32) {
        return MessageHashUtils.toEthSignedMessageHash(
            keccak256(abi.encode(block.chainid, address(this), agentId, newWallet, deadline))
        );
    }

    function setAgentWallet(uint256 agentId, address newWallet, uint256 deadline, bytes calldata signature) external {
        _checkAuthorized(_requireOwned(agentId), msg.sender, agentId);
        require(block.timestamp <= deadline, "MockERC8004Identity: expired");
        require(
            SignatureChecker.isValidSignatureNow(newWallet, walletProofDigest(agentId, newWallet, deadline), signature),
            "MockERC8004Identity: bad wallet proof"
        );
        _setWallet(agentId, newWallet);
    }

    function getAgentWallet(uint256 agentId) external view returns (address) {
        return _agentWallets[agentId];
    }

    function unsetAgentWallet(uint256 agentId) external {
        _checkAuthorized(_requireOwned(agentId), msg.sender, agentId);
        _setWallet(agentId, address(0));
    }

    function _register(address owner, string memory agentURI) private returns (uint256 agentId) {
        agentId = ++lastAgentId;
        _mint(owner, agentId);
        _agentURIs[agentId] = agentURI;
        _setWallet(agentId, owner);
        emit Registered(agentId, agentURI, owner);
    }

    function _setWallet(uint256 agentId, address wallet) private {
        _agentWallets[agentId] = wallet;
        emit MetadataSet(agentId, "agentWallet", "agentWallet", abi.encodePacked(wallet));
    }

    function _setMetadata(uint256 agentId, string memory metadataKey, bytes memory metadataValue) private {
        require(keccak256(bytes(metadataKey)) != RESERVED_KEY_HASH, "MockERC8004Identity: reserved key");
        _metadata[agentId][metadataKey] = metadataValue;
        emit MetadataSet(agentId, metadataKey, metadataKey, metadataValue);
    }

    /// @dev The standard clears the agent wallet whenever the agent changes hands.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);
        if (from != address(0) && _agentWallets[tokenId] != address(0)) _setWallet(tokenId, address(0));
    }
}
