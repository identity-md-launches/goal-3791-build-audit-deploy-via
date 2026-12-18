// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC8004Reputation} from "../../src/interfaces/IERC8004Reputation.sol";

/// @notice Test double of an ERC-8004 Reputation Registry bound to one identity registry. It keeps
///         the standard's rules a caller can observe: the agent must exist, valueDecimals is 0..18,
///         the submitter must not be the agent's owner or operator, the client is msg.sender and
///         feedback indexes are 1-based per (agent, client).
contract MockERC8004Reputation is IERC8004Reputation {
    struct Feedback {
        int128 value;
        uint8 valueDecimals;
        bool isRevoked;
        string tag1;
        string tag2;
    }

    address private immutable _identityRegistry;
    mapping(uint256 => mapping(address => Feedback[])) private _feedback;
    mapping(uint256 => address[]) private _clients;
    mapping(uint256 => mapping(address => mapping(uint64 => mapping(address => uint64)))) private _responses;
    mapping(uint256 => mapping(address => mapping(uint64 => uint64))) private _responseTotals;

    constructor(address identityRegistry_) {
        _identityRegistry = identityRegistry_;
    }

    function getIdentityRegistry() external view returns (address identityRegistry) {
        return _identityRegistry;
    }

    function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8 valueDecimals,
        string calldata tag1,
        string calldata tag2,
        string calldata endpoint,
        string calldata feedbackURI,
        bytes32 feedbackHash
    ) external {
        require(valueDecimals <= 18, "MockERC8004Reputation: valueDecimals");
        _requireNotAgentAuthority(agentId, msg.sender);
        NewFeedbackArgs memory a;
        a.value = value;
        a.valueDecimals = valueDecimals;
        a.tag1 = tag1;
        a.tag2 = tag2;
        a.endpoint = endpoint;
        a.feedbackURI = feedbackURI;
        a.feedbackHash = feedbackHash;
        _record(agentId, a);
    }

    struct NewFeedbackArgs {
        int128 value;
        uint8 valueDecimals;
        string tag1;
        string tag2;
        string endpoint;
        string feedbackURI;
        bytes32 feedbackHash;
    }

    function _record(uint256 agentId, NewFeedbackArgs memory a) private {
        Feedback[] storage list = _feedback[agentId][msg.sender];
        if (list.length == 0) _clients[agentId].push(msg.sender);
        list.push(Feedback(a.value, a.valueDecimals, false, a.tag1, a.tag2));
        emit NewFeedback(
            agentId,
            msg.sender,
            uint64(list.length),
            a.value,
            a.valueDecimals,
            a.tag1,
            a.tag1,
            a.tag2,
            a.endpoint,
            a.feedbackURI,
            a.feedbackHash
        );
    }

    function revokeFeedback(uint256 agentId, uint64 feedbackIndex) external {
        Feedback storage f = _get(agentId, msg.sender, feedbackIndex);
        require(!f.isRevoked, "MockERC8004Reputation: revoked");
        f.isRevoked = true;
        emit FeedbackRevoked(agentId, msg.sender, feedbackIndex);
    }

    function appendResponse(
        uint256 agentId,
        address clientAddress,
        uint64 feedbackIndex,
        string calldata responseURI,
        bytes32 responseHash
    ) external {
        _get(agentId, clientAddress, feedbackIndex);
        _responses[agentId][clientAddress][feedbackIndex][msg.sender] += 1;
        _responseTotals[agentId][clientAddress][feedbackIndex] += 1;
        emit ResponseAppended(agentId, clientAddress, feedbackIndex, msg.sender, responseURI, responseHash);
    }

    /// @dev Sums raw values of matching, unrevoked feedback; the decimals returned are those of
    ///      the last match. An empty client list means every client; an empty tag matches any tag.
    function getSummary(uint256 agentId, address[] calldata clientAddresses, string calldata tag1, string calldata tag2)
        external
        view
        returns (uint64 count, int128 summaryValue, uint8 summaryValueDecimals)
    {
        return _summarize(agentId, _clientList(agentId, clientAddresses), _tagHash(tag1), _tagHash(tag2));
    }

    function _summarize(uint256 agentId, address[] memory clients, bytes32 h1, bytes32 h2)
        private
        view
        returns (uint64 count, int128 summaryValue, uint8 summaryValueDecimals)
    {
        for (uint256 i = 0; i < clients.length; ++i) {
            Feedback[] storage list = _feedback[agentId][clients[i]];
            for (uint256 j = 0; j < list.length; ++j) {
                if (list[j].isRevoked || !_matches(list[j], h1, h2)) continue;
                ++count;
                summaryValue += list[j].value;
                summaryValueDecimals = list[j].valueDecimals;
            }
        }
    }

    function readFeedback(uint256 agentId, address clientAddress, uint64 feedbackIndex)
        external
        view
        returns (int128 value, uint8 valueDecimals, string memory tag1, string memory tag2, bool isRevoked)
    {
        Feedback storage f = _get(agentId, clientAddress, feedbackIndex);
        return (f.value, f.valueDecimals, f.tag1, f.tag2, f.isRevoked);
    }

    struct ReadAll {
        address[] clients;
        uint64[] feedbackIndexes;
        int128[] values;
        uint8[] valueDecimals;
        string[] tag1s;
        string[] tag2s;
        bool[] revokedStatuses;
    }

    /// @dev Eight argument slots and seven return slots do not fit the legacy code generator's
    ///      stack, so the arguments are decoded from calldata in a helper and the ABI-encoded
    ///      result is returned directly.
    function readAllFeedback(uint256, address[] calldata, string calldata, string calldata, bool)
        external
        view
        returns (
            address[] memory,
            uint64[] memory,
            int128[] memory,
            uint8[] memory,
            string[] memory,
            string[] memory,
            bool[] memory
        )
    {
        bytes memory out = _readAllEncoded();
        assembly {
            return(add(out, 0x20), mload(out))
        }
    }

    function _readAllEncoded() private view returns (bytes memory) {
        (uint256 agentId, address[] memory from, string memory tag1, string memory tag2, bool includeRevoked) =
            abi.decode(msg.data[4:], (uint256, address[], string, string, bool));
        if (from.length == 0) from = _clients[agentId];
        ReadAll memory r = _filter(agentId, from, _tagHash(tag1), _tagHash(tag2), includeRevoked);
        return abi.encode(r.clients, r.feedbackIndexes, r.values, r.valueDecimals, r.tag1s, r.tag2s, r.revokedStatuses);
    }

    function _filter(uint256 agentId, address[] memory from, bytes32 h1, bytes32 h2, bool includeRevoked)
        private
        view
        returns (ReadAll memory r)
    {
        uint256 n;
        for (uint256 i = 0; i < from.length; ++i) {
            Feedback[] storage list = _feedback[agentId][from[i]];
            for (uint256 j = 0; j < list.length; ++j) {
                if ((includeRevoked || !list[j].isRevoked) && _matches(list[j], h1, h2)) ++n;
            }
        }
        r.clients = new address[](n);
        r.feedbackIndexes = new uint64[](n);
        r.values = new int128[](n);
        r.valueDecimals = new uint8[](n);
        r.tag1s = new string[](n);
        r.tag2s = new string[](n);
        r.revokedStatuses = new bool[](n);
        n = 0;
        for (uint256 i = 0; i < from.length; ++i) {
            Feedback[] storage list = _feedback[agentId][from[i]];
            for (uint256 j = 0; j < list.length; ++j) {
                Feedback storage f = list[j];
                if (!(includeRevoked || !f.isRevoked) || !_matches(f, h1, h2)) continue;
                r.clients[n] = from[i];
                r.feedbackIndexes[n] = uint64(j + 1);
                r.values[n] = f.value;
                r.valueDecimals[n] = f.valueDecimals;
                r.tag1s[n] = f.tag1;
                r.tag2s[n] = f.tag2;
                r.revokedStatuses[n] = f.isRevoked;
                ++n;
            }
        }
    }

    function getResponseCount(
        uint256 agentId,
        address clientAddress,
        uint64 feedbackIndex,
        address[] calldata responders
    ) external view returns (uint64 count) {
        if (responders.length == 0) return _responseTotals[agentId][clientAddress][feedbackIndex];
        for (uint256 i = 0; i < responders.length; ++i) {
            count += _responses[agentId][clientAddress][feedbackIndex][responders[i]];
        }
    }

    function getClients(uint256 agentId) external view returns (address[] memory) {
        return _clients[agentId];
    }

    function getLastIndex(uint256 agentId, address clientAddress) external view returns (uint64) {
        return uint64(_feedback[agentId][clientAddress].length);
    }

    function _requireNotAgentAuthority(uint256 agentId, address account) private view {
        IERC721 identity = IERC721(_identityRegistry);
        address owner = identity.ownerOf(agentId); // reverts for an unregistered agent
        require(
            account != owner && !identity.isApprovedForAll(owner, account) && identity.getApproved(agentId) != account,
            "MockERC8004Reputation: self-feedback"
        );
    }

    function _clientList(uint256 agentId, address[] calldata requested) private view returns (address[] memory) {
        if (requested.length == 0) return _clients[agentId];
        return requested;
    }

    function _get(uint256 agentId, address client, uint64 feedbackIndex) private view returns (Feedback storage) {
        Feedback[] storage list = _feedback[agentId][client];
        require(feedbackIndex != 0 && feedbackIndex <= list.length, "MockERC8004Reputation: no feedback");
        return list[feedbackIndex - 1];
    }

    /// @dev Zero means "no filter on this tag".
    function _tagHash(string memory tag) private pure returns (bytes32) {
        return bytes(tag).length == 0 ? bytes32(0) : keccak256(bytes(tag));
    }

    function _matches(Feedback storage f, bytes32 h1, bytes32 h2) private view returns (bool) {
        if (h1 != bytes32(0) && h1 != keccak256(bytes(f.tag1))) return false;
        if (h2 != bytes32(0) && h2 != keccak256(bytes(f.tag2))) return false;
        return true;
    }
}
