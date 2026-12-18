// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyPool} from "../../src/staking/BountyPool.sol";

contract BountyPoolHarness {
    using BountyPool for BountyPool.Pool;

    BountyPool.Pool public pool;

    function distribute(uint256 x) external {
        pool.distribute(x);
    }

    function enter(uint256 amount) external returns (uint256) {
        return pool.enter(amount);
    }

    function exit(uint256 amount) external {
        pool.exit(amount);
    }

    function pending(uint256 amount, uint256 debt) external view returns (uint256) {
        return pool.pending(amount, debt);
    }
}

contract BountyPoolTest is Test {
    BountyPoolHarness internal h;

    function setUp() public {
        h = new BountyPoolHarness();
    }

    function test_DistributeWithoutStakeIsParkedForFirstStaker() public {
        h.distribute(0);
        h.distribute(7);
        (uint256 staked, uint256 acc, uint256 unallocated) = h.pool();
        assertEq(staked, 0);
        assertEq(acc, 0);
        assertEq(unallocated, 7);
        uint256 debt = h.enter(7);
        (,, unallocated) = h.pool();
        assertEq(unallocated, 0);
        assertEq(debt, 0);
        assertEq(h.pending(7, debt), 7);
    }

    /// @dev With a floored checkpoint this sequence pays 8 units out of 7 funded: B and C enter at
    ///      acc = 0.5 and would each be credited the half unit they never earned.
    function test_CheckpointRoundingNeverOverpays() public {
        uint256 debtA = h.enter(2);
        h.distribute(1); // acc = 0.5
        uint256 debtB = h.enter(1);
        uint256 debtC = h.enter(1);
        assertEq(debtB, 1, "checkpoint rounds up");
        assertEq(h.pending(1, debtB), 0, "and the accrual saturates at zero");
        h.distribute(4); // acc = 1.5
        h.distribute(2); // acc = 2.0
        uint256 paid = h.pending(2, debtA) + h.pending(1, debtB) + h.pending(1, debtC);
        assertEq(h.pending(2, debtA), 4);
        assertEq(h.pending(1, debtB), 1);
        assertLe(paid, 7);
    }

    function test_ExitUnderflowReverts() public {
        h.enter(5);
        vm.expectRevert();
        h.exit(6);
    }

    /// @dev Any interleaving of stakes, funding and exits pays out at most what was funded.
    function testFuzz_PayoutsNeverExceedFunding(uint256 seed) public {
        uint256[] memory amounts = new uint256[](12);
        uint256[] memory debts = new uint256[](12);
        bool[] memory live = new bool[](12);
        uint256 n;
        uint256 funded;
        uint256 paid;
        for (uint256 step = 0; step < 40; ++step) {
            uint256 r = uint256(keccak256(abi.encode(seed, step)));
            uint256 op = r % 3;
            if (op == 0 && n < 12) {
                amounts[n] = 1 + (r >> 8) % 1e9;
                debts[n] = h.enter(amounts[n]);
                live[n] = true;
                ++n;
            } else if (op == 1) {
                uint256 x = (r >> 8) % 1e12;
                h.distribute(x);
                funded += x;
            } else if (n != 0) {
                uint256 i = (r >> 8) % n;
                if (live[i]) {
                    paid += h.pending(amounts[i], debts[i]);
                    h.exit(amounts[i]);
                    live[i] = false;
                }
            }
        }
        for (uint256 i = 0; i < n; ++i) {
            if (live[i]) paid += h.pending(amounts[i], debts[i]);
        }
        assertLe(paid, funded);
    }
}
