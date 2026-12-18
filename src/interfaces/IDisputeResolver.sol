// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IDisputeResolver
/// @notice The imd.fun / ERC-8004 dispute oracle as SecurityStaking sees it: a contract that
///         publishes a bounded panel of M signers, each bound to one ERC-8004 agent identity, and
///         the account that collects dispute fees. SecurityStaking owns the threshold N, the
///         EIP-712 verdict type and all signature checking (docs/SPEC.md section 4.6).
/// @dev The resolver is set by the SecurityStaking owner with `setDisputeResolver(resolver, N)`.
///      SecurityStaking never trusts a later answer of this contract for a position that already
///      exists: the panel, the identity registry and the fee recipient are read once, when the
///      position is opened, and snapshotted.
interface IDisputeResolver {
    /// @notice The ERC-8004 Identity Registry the panel's `agentIds` live in.
    function identityRegistry() external view returns (address);

    /// @notice The account credited with dispute fees. MUST NOT be the zero address.
    function feeRecipient() external view returns (address);

    /// @notice Number of panel members, M. SecurityStaking requires 1 <= M <= 16.
    function panelSize() external view returns (uint256);

    /// @notice The whole panel. `signers[i]` signs verdicts for agent `agentIds[i]`.
    /// @dev Both arrays have length `panelSize()`. SecurityStaking rejects a panel with a zero
    ///      signer, a repeated signer or a repeated agent id.
    function getPanel() external view returns (address[] memory signers, uint256[] memory agentIds);

    /// @notice Whether `signer` is on the current panel and, if so, for which agent.
    function isPanelMember(address signer) external view returns (bool member, uint256 agentId);
}
