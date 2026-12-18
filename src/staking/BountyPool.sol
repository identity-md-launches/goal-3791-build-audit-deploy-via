// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ModelHubSpec} from "../interfaces/ModelHubSpec.sol";

/// @title BountyPool
/// @notice The bounty accumulator of one `(commitHash, token)` pool of SecurityStaking
///         (docs/SPEC.md section 4.7). Internal functions only: inlined, deploys nothing.
/// @dev Rounding, all of it against the claimant so the pool can never owe more than it was funded:
///      - `distribute` floors `x * 1e18 / totalStaked`; the remainder stays in the contract as dust
///        that is still counted by `totalAccounted`.
///      - a position's checkpoint (`rewardDebt`) is rounded UP and its accrual is rounded DOWN, so
///        `pending <= amount * (acc - accAtEntry) / 1e18`, the exact share. Flooring both, as a naive
///        accumulator does, lets a position collect up to one unit more than its share, which summed
///        over positions would exceed the funded bounty.
library BountyPool {
    struct Pool {
        uint256 totalStaked; // live (non-terminal) stake of the pool
        uint256 acc; // bounty per staked unit, scaled by BOUNTY_PRECISION
        uint256 unallocated; // bounty funded while nobody was staked
    }

    /// @notice Share `x` among the live stake, or park it when there is none.
    function distribute(Pool storage pool, uint256 x) internal {
        if (x == 0) return;
        uint256 staked = pool.totalStaked;
        if (staked == 0) {
            pool.unallocated += x;
        } else {
            pool.acc += Math.mulDiv(x, ModelHubSpec.BOUNTY_PRECISION, staked);
        }
    }

    /// @notice Add `amount` of stake; returns the position's checkpoint. Parked bounty goes to it.
    function enter(Pool storage pool, uint256 amount) internal returns (uint256 rewardDebt) {
        rewardDebt = Math.mulDiv(amount, pool.acc, ModelHubSpec.BOUNTY_PRECISION, Math.Rounding.Ceil);
        pool.totalStaked += amount;
        uint256 parked = pool.unallocated;
        if (parked != 0) {
            pool.unallocated = 0;
            distribute(pool, parked);
        }
    }

    /// @notice Remove `amount` of stake (the position became terminal).
    function exit(Pool storage pool, uint256 amount) internal {
        pool.totalStaked -= amount;
    }

    /// @notice Gross bounty accrued by a position of `amount` with checkpoint `rewardDebt`.
    function pending(Pool storage pool, uint256 amount, uint256 rewardDebt) internal view returns (uint256) {
        uint256 accrued = Math.mulDiv(amount, pool.acc, ModelHubSpec.BOUNTY_PRECISION);
        return accrued > rewardDebt ? accrued - rewardDebt : 0;
    }
}
