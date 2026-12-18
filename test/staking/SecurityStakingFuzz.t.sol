// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISecurityStaking} from "../../src/interfaces/ISecurityStaking.sol";
import {ModelHubSpec} from "../../src/interfaces/ModelHubSpec.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {StakingBase} from "./StakingBase.sol";

/// @notice Fuzz tests of SecurityStaking: conservation of every payout path, decimals, and a random
///         walk over the whole state machine with the solvency invariant checked at every step.
contract SecurityStakingFuzzTest is StakingBase {
    function _claim(address who, MockERC20 token) internal view returns (uint256) {
        return staking.claimable(who, address(token));
    }

    function _token(uint8 decimals) internal returns (MockERC20 token) {
        token = new MockERC20("Fuzz", "FUZZ", decimals);
        vm.prank(owner);
        staking.addSupportedStablecoin(address(token));
    }

    /// @dev A slash credits exactly S + B, split 70 / 20 / remainder, for any decimals and amount.
    function testFuzz_SlashConservesExactly(uint8 decimals, uint256 amount) public {
        decimals = uint8(bound(decimals, 6, 18));
        MockERC20 token = _token(decimals);
        uint256 minimum = staking.minStakeFor(address(token));
        assertEq(minimum, 100 * 10 ** decimals);
        amount = bound(amount, minimum, minimum * 1e9);
        uint256 id = _stakeAs(auditor, COMMIT, token, amount);
        _dispute(id);
        _resolve(id, true);

        uint256 bond = amount / 10;
        uint256 toWhistleblower = amount * 7000 / 10_000;
        uint256 toTreasury = amount * 2000 / 10_000;
        uint256 toFee = _claim(feeRecipient, token);
        assertEq(_claim(challenger, token), toWhistleblower + bond);
        assertEq(_claim(treasury, token), toTreasury);
        assertEq(toWhistleblower + toTreasury + toFee, amount, "the three parts sum to the stake");
        assertGe(toFee, amount / 10);
        assertLe(toFee, amount / 10 + 2, "at most two units of rounding dust");
        assertEq(_claim(auditor, token), 0);
        assertEq(staking.totalAccounted(address(token)), amount + bond);
        _assertSolvent(token);
    }

    /// @dev A rejection credits exactly B (10% fee, rest treasury); an expiry exactly B to treasury.
    function testFuzz_RejectAndExpireConserveBond(uint256 amount, bool expire) public {
        amount = bound(amount, 100e6, 1e15);
        uint256 id = _stake(amount);
        uint256 bond = amount / 10;
        _commitAs(challenger, id);
        if (expire) {
            skip(1 days + 1);
            staking.expireChallenge(id);
            assertEq(_claim(treasury, usdc), bond);
            assertEq(_claim(feeRecipient, usdc), 0);
        } else {
            _revealAs(challenger, id);
            _resolve(id, false);
            assertEq(_claim(feeRecipient, usdc), bond / 10);
            assertEq(_claim(treasury, usdc) + _claim(feeRecipient, usdc), bond);
        }
        assertEq(_claim(challenger, usdc), 0);
        assertEq(_claim(auditor, usdc), 0);
        assertEq(staking.totalStaked(COMMIT, address(usdc)), amount);
        _assertSolvent(usdc);
    }

    /// @dev A timeout credits exactly S + B back to their owners.
    function testFuzz_TimeoutRefundsExactly(uint256 amount, uint256 wait) public {
        amount = bound(amount, 100e6, 1e15);
        wait = bound(wait, 14 days + 1, 400 days);
        uint256 id = _stake(amount);
        _dispute(id);
        skip(wait);
        staking.exitOracleTimeout(id);
        assertEq(_claim(auditor, usdc), amount);
        assertEq(_claim(challenger, usdc), amount / 10);
        assertEq(_claim(treasury, usdc) + _claim(feeRecipient, usdc), 0);
        _assertSolvent(usdc);
    }

    /// @dev A release credits exactly S + gross; the fee uses the snapshotted rate.
    function testFuzz_ReleaseConserves(uint256 amount, uint256 bounty, uint256 feeBps) public {
        amount = bound(amount, 100e6, 1e15);
        bounty = bound(bounty, 1, 1e15);
        feeBps = bound(feeBps, 0, 1500);
        vm.prank(owner);
        staking.tuneEconomicParams(100e6, 7 days, feeBps);
        uint256 id = _stake(amount);
        _bounty(COMMIT, usdc, bounty);
        vm.prank(owner);
        staking.tuneEconomicParams(100e6, 7 days, 1500 - feeBps); // must not matter
        uint256 gross = staking.pendingBounty(id);
        assertLe(gross, bounty);
        skip(7 days);
        vm.prank(auditor);
        staking.release(id);
        uint256 fee = gross * feeBps / 10_000;
        assertEq(_claim(treasury, usdc), fee);
        assertEq(_claim(auditor, usdc), amount + gross - fee);
        _assertSolvent(usdc);
    }

    /// @dev The window in which a position can be challenged or released follows the snapshot.
    function testFuzz_ChallengeWindow(uint256 period, uint256 elapsed) public {
        period = bound(period, 1 days, 14 days);
        elapsed = bound(elapsed, 0, 30 days);
        vm.prank(owner);
        staking.tuneEconomicParams(100e6, period, 500);
        uint256 id = _stake(100e6);
        skip(elapsed);
        _fund(usdc, challenger, 10e6);
        if (elapsed < period) {
            vm.prank(auditor);
            vm.expectRevert();
            staking.release(id);
            vm.prank(challenger);
            staking.commitChallenge(id, bytes32(uint256(1)));
        } else {
            vm.prank(challenger);
            vm.expectRevert();
            staking.commitChallenge(id, bytes32(uint256(1)));
            vm.prank(auditor);
            staking.release(id);
        }
    }

    /// @dev Bounties shared by several stakers never pay out more than was funded.
    function testFuzz_BountySharingIsSolvent(uint256 a, uint256 b, uint256 f1, uint256 f2) public {
        a = bound(a, 100e6, 1e13);
        b = bound(b, 100e6, 1e13);
        f1 = bound(f1, 1, 1e13);
        f2 = bound(f2, 1, 1e13);
        uint256 idA = _stakeAs(auditor, COMMIT, usdc, a);
        _bounty(COMMIT, usdc, f1);
        uint256 idB = _stakeAs(stranger, COMMIT, usdc, b);
        _bounty(COMMIT, usdc, f2);
        assertLe(staking.pendingBounty(idA) + staking.pendingBounty(idB), f1 + f2);
        skip(7 days);
        vm.prank(auditor);
        staking.release(idA);
        vm.prank(stranger);
        staking.release(idB);
        uint256 credited = _claim(auditor, usdc) + _claim(stranger, usdc) + _claim(treasury, usdc);
        assertLe(credited, a + b + f1 + f2);
        assertGe(credited + 4, a + b + f1 + f2, "only rounding dust is left behind");
        _assertSolvent(usdc);
    }

    // ------------------------------------------------------------ random walk

    address[3] internal auditors = [makeAddr("aud0"), makeAddr("aud1"), makeAddr("aud2")];
    uint256 internal stakedIn;
    uint256 internal bondsIn;
    uint256 internal bountiesIn;

    /// @dev Time only moves forward.
    function _warpAtLeast(uint256 timestamp) internal {
        if (vm.getBlockTimestamp() < timestamp) vm.warp(timestamp);
    }

    function _walkStep(uint256 r) internal {
        uint256 count = staking.positionCount();
        uint256 op = r % 7;
        if (count == 0 || op == 0) {
            uint256 amount = 100e6 + (r >> 16) % 1e10;
            _stakeAs(auditors[(r >> 80) % 3], (r >> 90) % 2 == 0 ? COMMIT : COMMIT2, usdc, amount);
            stakedIn += amount;
            return;
        }
        uint256 id = 1 + (r >> 8) % count;
        ISecurityStaking.Position memory p = staking.getPosition(id);
        if (op == 1) {
            uint256 amount = 1 + (r >> 16) % 1e10;
            _bounty(p.commitHash, usdc, amount);
            bountiesIn += amount;
        } else if (op == 2) {
            if (p.state == ISecurityStaking.PositionState.ACTIVE && block.timestamp < p.challengeDeadline) {
                _commitAs(challenger, id);
                bondsIn += p.bond;
            }
        } else if (op == 3) {
            if (p.state == ISecurityStaking.PositionState.CHALLENGE_COMMITTED) {
                if ((r >> 16) % 2 == 0 && block.timestamp < staking.getChallenge(id).revealDeadline) {
                    _revealAs(challenger, id);
                } else {
                    _warpAtLeast(uint256(staking.getChallenge(id).revealDeadline) + 1);
                    staking.expireChallenge(id);
                }
            }
        } else if (op == 4) {
            if (p.state == ISecurityStaking.PositionState.DISPUTED) {
                uint256 choice = (r >> 16) % 3;
                if (choice == 2 || block.timestamp > staking.getChallenge(id).oracleDeadline) {
                    _warpAtLeast(uint256(staking.getChallenge(id).oracleDeadline) + 1);
                    staking.exitOracleTimeout(id);
                } else {
                    _resolve(id, choice == 0);
                }
            }
        } else if (op == 5) {
            if (p.state == ISecurityStaking.PositionState.ACTIVE) {
                _warpAtLeast(p.challengeDeadline);
                vm.prank(p.auditor);
                staking.release(id);
            }
        } else {
            skip((r >> 16) % 2 days);
        }
    }

    /// @dev Drive every position to a terminal state with calls anyone (or its auditor) can make.
    function _finish(uint256 id) internal {
        ISecurityStaking.PositionState state = _state(id);
        if (state == ISecurityStaking.PositionState.CHALLENGE_COMMITTED) {
            _warpAtLeast(uint256(staking.getChallenge(id).revealDeadline) + 1);
            staking.expireChallenge(id);
        } else if (state == ISecurityStaking.PositionState.DISPUTED) {
            _warpAtLeast(uint256(staking.getChallenge(id).oracleDeadline) + 1);
            staking.exitOracleTimeout(id);
        }
        ISecurityStaking.Position memory p = staking.getPosition(id);
        if (p.state == ISecurityStaking.PositionState.ACTIVE) {
            _warpAtLeast(p.challengeDeadline);
            vm.prank(p.auditor);
            staking.release(id);
        }
        assertGe(uint8(_state(id)), uint8(ISecurityStaking.PositionState.RELEASED), "terminal");
    }

    function _withdrawAll(address who) internal returns (uint256 amount) {
        amount = _claim(who, usdc);
        if (amount == 0) return 0;
        vm.prank(who);
        assertEq(staking.withdraw(address(usdc)), amount);
    }

    function testFuzz_RandomWalkStaysSolventAndEveryPositionEnds(uint256 seed) public {
        for (uint256 step = 0; step < 30; ++step) {
            _walkStep(uint256(keccak256(abi.encode(seed, step))));
            _assertSolvent(usdc);
        }
        uint256 count = staking.positionCount();
        for (uint256 id = 1; id <= count; ++id) {
            _finish(id);
        }
        assertEq(staking.totalStaked(COMMIT, address(usdc)) + staking.totalStaked(COMMIT2, address(usdc)), 0);

        uint256 out = _withdrawAll(challenger) + _withdrawAll(treasury) + _withdrawAll(feeRecipient);
        for (uint256 i = 0; i < 3; ++i) {
            out += _withdrawAll(auditors[i]);
        }
        uint256 left = stakedIn + bondsIn + bountiesIn - out;
        assertEq(usdc.balanceOf(address(staking)), left);
        assertEq(staking.totalAccounted(address(usdc)), left);
        // stakes and bonds are always paid out in full: only bounty (unallocated or dust) remains
        assertLe(left, bountiesIn);
    }
}
