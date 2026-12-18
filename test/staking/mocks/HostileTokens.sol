// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MockERC20} from "../../mocks/MockERC20.sol";

/// @notice ERC-20 that calls back into a target during transfers, to prove the reentrancy guard.
contract ReentrantERC20 is MockERC20 {
    address public target;
    bytes public payload;
    bool public armed;
    bool public lastCallOk;
    bytes public lastCallReturn;

    constructor() MockERC20("Reentrant", "REENT", 6) {}

    function arm(address target_, bytes calldata payload_) external {
        target = target_;
        payload = payload_;
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (armed && from != address(0)) {
            armed = false;
            (lastCallOk, lastCallReturn) = target.call(payload);
        }
    }
}

/// @notice ERC-20 whose transfers into `sink` shrink the sink's balance (negative rebase).
contract ShrinkingERC20 is MockERC20 {
    address public sink;

    constructor() MockERC20("Shrink", "SHRINK", 6) {}

    function setSink(address sink_) external {
        sink = sink_;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (to == sink && sink != address(0) && from != address(0)) {
            super._update(to, address(0), balanceOf(to));
        }
    }
}

/// @notice ERC-20 that credits more than was sent (positive rebase on transfer).
contract BonusERC20 is MockERC20 {
    constructor() MockERC20("Bonus", "BONUS", 6) {}

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (from != address(0) && to != address(0)) super._update(address(0), to, 1);
    }
}

/// @notice ERC-20 that can block one account from receiving, like a blacklist.
contract BlockingERC20 is MockERC20 {
    mapping(address => bool) public blocked;

    constructor() MockERC20("Blocking", "BLOCK", 6) {}

    function setBlocked(address account, bool isBlocked) external {
        blocked[account] = isBlocked;
    }

    function _update(address from, address to, uint256 value) internal override {
        require(!blocked[to], "blocked");
        super._update(from, to, value);
    }
}

/// @notice Token whose `decimals()` reverts.
contract NoDecimalsToken {
    function decimals() external pure returns (uint8) {
        revert("no decimals");
    }
}
