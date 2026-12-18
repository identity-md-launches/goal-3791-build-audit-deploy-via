# Stateful invariant suite: ModelRegistry, SecurityStaking, AgentReputationAdapter

Target `invariants` of batch `implement-v2`. Scope: `test/invariant/**`, `src/**`,
`docs/audit/invariants.md`.

## Result

- No production defect was found. `src/**` is unchanged by this target; there is no fix to record.
- Every invariant holds over the campaign below, and every hostile call the handlers made was refused.
- The suite is not vacuous: every operation it is meant to reach succeeded at least once in the
  fuzz campaign (table below), and nine defects seeded into `src/**` were each caught by it.

## Files

| Path | Content |
| --- | --- |
| `test/invariant/ModelHubInvariant.t.sol` | 7 invariants, `afterInvariant`, 2 scripted lifecycle tests |
| `test/invariant/handlers/HubHandlerBase.sol` | actors, seed splitting, call/success counters, violation log |
| `test/invariant/handlers/HubRegistryHandler.sol` | ModelRegistry handler and ghost |
| `test/invariant/handlers/HubStakingHandler.sol` | SecurityStaking handler and ghost |
| `test/invariant/handlers/HubAdapterHandler.sol` | AgentReputationAdapter handler and ghost |

## Setup under test

The three real contracts are wired as deployed: one `ModelRegistry`, a `SecurityStaking` and an
`AgentReputationAdapter` bound to it (no `MockModelRegistry`). Supporting contracts are the existing
mocks in `test/mocks/**` (ERC-20, ERC-8004 identity and reputation, dispute resolver, ERC-1271 wallet).

- Actors: six EOAs shared by all handlers; one ERC-1271 wallet that owns, maintains and signs for
  repositories; two staking owners; three treasuries and three dispute-fee recipients (one of each is
  also an actor, so payees and parties overlap).
- Tokens: 6, 18 and 8 decimals (the third is supported only once the owner adds it), plus a 5- and a
  19-decimal token that must never become supported.
- Panel seats: actor 0 (an EOA that also stakes and challenges), an ERC-1271 wallet, an EOA, an EOA
  that owns two agents, the agent wallet of that EOA's second agent (shares a controller, SS-03),
  actor 2, and three more EOAs. Resolver A carries a 5-seat panel that the resolver swaps for another
  5-seat panel during the run; resolver B carries a 3-seat panel. The owner moves between A (3- or
  4-of-5) and B (2- or 3-of-3).
- Time: handlers advance time themselves (1 s to 14 days + 1 s, or straight to a position's
  deadline), so releases, expiries and oracle timeouts are reached inside one run.
- Every run starts from a seeded state: two repositories (one owned by the ERC-1271 wallet, one a
  fine-tune of the other) with three commits, two open positions and one bounty.

Because the repository runs invariants with `fail_on_revert = false`, a handler never lets the call
under test revert the handler: each call goes through `try/catch`, the handler predicts from its ghost
alone whether the call must succeed, and a wrong prediction in either direction ("expected revert but
succeeded", "expected success but reverted") is recorded as a violation. Every invariant asserts the
violation count of all three handlers is zero.

## Invariants

| Invariant | Asserts |
| --- | --- |
| `invariant_stakingSolvencyAndConservation` | Per token: `balanceOf(staking) == totalAccounted + donations`; `totalAccounted == in - out`; `totalAccounted == sum(credits) + live stakes + live bonds + unpaid bounty`; each `claimable` equals the ghost ledger; credited == open credits + withdrawn (a credit is consumed once); slashed stake == sum of the three slash parts, dust included |
| `invariant_stakingPositionsSettleOnceOnSnapshottedTerms` | Every position equals its ghost: auditor, token, commit, amount, bond, fee, threshold, treasury, resolver, identity registry, fee recipient and panel hash never change after `stake`; state, deadline and round follow the ghost's transitions; a position reaches a terminal state exactly once; challenge records are zeroed unless live or slashed; per pool, live stake equals the ghost's and `sum(pendingBounty) + unallocated <= funded - paid` |
| `invariant_stakingOwnerIsBoundedAndSupportAppendOnly` | `minStake` in [10e6, 1_000_000e6], `challengePeriod` in [1 d, 14 d], fee <= 1500 bps and all equal to the last accepted setter call; treasury never zero; stablecoin list append-only, never delisted, 5/19-decimal tokens never supported; owner/pending owner equal the ghost; after `renounceOwnership` the owner stays zero |
| `invariant_registryHistoryAppendOnlyAndLineageAcyclic` | Repository enumeration and every history are append-only and equal to the ghost; slug, base, relation, creation time, and each commit's hash, parent, index, author, timestamp, CID and URI are immutable; each history is one parent chain ending at the head; BASE has no base; a derivative's base exists and is older; every walk to the root ends at a BASE in fewer steps than there are repositories; derivative lists are append-only |
| `invariant_registryRolesAreIsolated` | For every repository and account, `isRepoWriter` is true only for that repository's owner and maintainer; nonces equal accepted signed pushes plus invalidations |
| `invariant_adapterRecordsAreAuthenticatedAndAppendOnly` | Every attestation and benchmark equals a ghost record made by a caller the ghost's own authority model accepted, for an existing commit; per-commit indexes are append-only and list each record once; one ERC-8004 feedback per benchmark and none in a foreign namespace; `isAgentAuthority` equals the ghost model for every actor and agent |
| `invariant_wiringIsImmutable` | Staking and adapter stay bound to the registry; none of the three holds ether; registry and adapter hold no tokens |

`afterInvariant` re-runs every check at the end of each run and requires the run to have done real work.
The slash split is computed in the handler from the specification (70% and 20% floored, the remainder
to the dispute fee, remainder - 10% <= 2 units) and compared with the contract through the credit
ledger; stake amounts are odd so the dust is non-zero.

Hostile calls made by the handlers, all of which must revert: non-owner and out-of-range setters,
duplicate / zero / wrong-decimals stablecoins, invalid thresholds and code-less resolvers, calls by
former owners after renunciation, stakes below the minimum / on unknown commits / in unsupported
tokens / pinned to stale terms / by a seat that would make the quorum unreachable, self-challenges,
zero commitments, early / wrong-salt / wrong-caller reveals, verdicts with a party's seat, with two
seats under one controller, below the threshold, with a seat twice, signed for the opposite outcome,
with another panel, or after the oracle deadline, every settlement entry point against a settled
position (including the verdict that settled it), a second withdrawal of a consumed credit, invalid /
duplicate slugs, wrong relation-base pairs, pushes by non-writers, former owners and former
maintainers, stale parents, empty CIDs, expired / wrong-key / wrong-nonce / stale-epoch signatures,
replayed signed pushes, attestations and benchmarks by non-authorities, self-benchmarks, oversized
URIs, empty tags, 19 decimals, code-less registries and reputation registries of another namespace.

## Campaign

Settings are the repository's, unchanged: `[invariant] runs = 32, depth = 64, fail_on_revert = false`,
`[fuzz] seed = 0x4d6f64656c487562`. Each of the 7 invariants runs 32 x 64 = 2048 handler calls
(14336 in total); with the fixed seed all seven campaigns replay the same sequences.

Command: `forge test --offline` (forge 1.9.0, solc 0.8.38). Outcome: 17 suites, 308 tests passed,
0 failed, 0 skipped; `ModelHubInvariantTest`: 7 invariants and 2 scripted tests passed,
`invariants (runs: 32, calls: 2048, reverts: 0)`.

Reachable transitions, measured over one campaign (32 runs, 2048 calls) with
`HUB_INVARIANT_STATS=1 forge test --offline --match-test invariant_stakingSolvencyAndConservation`,
as `successes / attempts`. The numbers include the per-run seeding (2 `createRepo`, 3 `pushCommit`,
1 `stake`, 1 `stakeWithTerms`, 1 `fundBounty` per run); a handler call that finds no eligible target
makes no attempt.

| Registry | ok / tried | Staking | ok / tried | Staking (owner, environment) | ok / tried |
| --- | --- | --- | --- | --- | --- |
| createRepo | 116 / 148 | stake | 96 / 154 | setTreasury | 16 / 24 |
| transferRepoOwnership | 91 / 102 | stakeWithTerms | 43 / 89 | tuneEconomicParams | 17 / 28 |
| acceptRepoOwnership | 35 / 89 | fundBounty | 83 / 132 | setDisputeResolver | 7 / 13 |
| setMaintainer | 83 / 98 | commitChallenge | 101 / 175 | addSupportedStablecoin | 2 / 9 |
| pushCommit | 160 / 200 | revealChallenge | 62 / 89 | transferOwnership | 13 / 15 |
| pushCommitBySig (EOA) | 21 / 60 | expireChallenge | 28 / 31 | acceptOwnership | 1 / 8 |
| pushCommitBySig (ERC-1271) | 12 / 21 | resolveDispute upheld | 20 / 38 | renounceOwnership | 2 / 8 |
| pushCommitBySig replay | 0 / 2 | resolveDispute rejected | 9 / 16 | warp | 42 / 42 |
| invalidateNonce | 78 / 90 | exitOracleTimeout | 20 / 28 | donate | 8 / 8 |
| **Adapter** | | release | 37 / 69 | resolver.setFeeRecipient | 12 / 12 |
| attest | 37 / 100 | withdraw | 29 / 88 | resolver.setPanel | 31 / 31 |
| submitBenchmark | 37 / 86 | second withdraw | 0 / 29 | re-settle (6 entry points) | 0 / 67 each |
| identity.approve | 24 / 24 | | | | |
| identity.setApprovalForAll | 19 / 19 | | | | |
| identity.transferFrom (owner) | 16 / 16 | | | | |
| identity.transferFrom (any caller) | 2 / 28 | | | | |

Rows that must be zero are zero: replayed signed pushes, second withdrawals, re-settlements. All three
terminal states were reached (SLASHED 20, TIMED_OUT 20, RELEASED 37) as were both non-terminal
challenge endings (rejected 9, expired 28). Thinly reached in the fuzz campaign: `acceptOwnership` (1),
`renounceOwnership` (2), `addSupportedStablecoin` (2); the scripted test
`test_scriptedStakingReachesEveryTerminalState` reaches each of them deterministically, together with
their rejected twins, and asserts the success counters, so reachability does not depend on the fuzzer.

Handler health: a diagnostic run with `FOUNDRY_INVARIANT_FAIL_ON_REVERT=true` (environment override,
configuration untouched) passes with `reverts: 0`, so no handler call reverts outside the `try/catch`
around the call under test.

## Failures seen while building the suite

All three were defects of the suite, not of `src/**`; none was resolved by weakening an assertion.

1. `no challenge left behind` after `resolveDispute(upheld = true)`. The first version of the position
   check required `getChallenge` to be zero for every position that is not in a live challenge.
   `ISecurityStaking.Challenge` documents the opposite for a slash ("Zeroed when a challenge ends
   without a slash") and `_slash` keeps the record. The check now requires the slashed position's
   record to equal the ghost's (challenger, commitment, evidence, deadlines) and still requires zero
   after a rejection, an expiry, a timeout and a release. Reproduction of the original report:
   `challenge(1000)`, `challenge(201)`, `adjudicate(15981)`.
2. `panic 0x11` inside a handler for `attest(type(uint256).max)`: `seed + k` overflowed in the commit
   picker. Seeds are now reduced before any addition. Found with the fail-on-revert diagnostic.
3. `fundBounty: hostile twin attempted` in the scripted test: the script had no refused `fundBounty`;
   two were added (zero amount, unknown commit).

## Seeded defects (does the suite bite?)

Each mutant was applied to `src/**`, the invariant campaign was run, and `src/**` was restored with
`git checkout src`. All nine were detected (7 of 7 invariants fail for eight of them, 3 of 7 for M4,
whose first report is in the registry invariants).

| Mutant | Change | First report |
| --- | --- | --- |
| M1 | `slashSplit` gives the dispute fee a floored 10% (dust lost) | withdraw pays something other than the ghost credit |
| M2 | `withdraw` leaves half of the credit | `withdraw.again: expected revert but succeeded` |
| M3 | `exitOracleTimeout` credits the challenger `bond + 1` | `credit equals the ghost ledger` |
| M4 | `acceptRepoOwnership` keeps the old maintainer | `writer set: true != false` |
| M5 | `attest` skips the agent-authority check | `attest: expected revert but succeeded` |
| M6 | `_checkSeat` skips the shared-controller rule (SS-03) | `resolveDispute: expected revert but succeeded` |
| M7 | a position snapshots a bounty fee of 0 | `stakeWithTerms: expected success but reverted` (terms hash) |
| M8 | `_reopen` does not extend the challenge deadline | `commitChallenge: expected success but reverted` |
| M9 | `pushCommitBySig` does not advance the nonce | `pushCommitBySig: expected success but reverted` |

## Coverage

`forge coverage --offline --ir-minimum --report summary --match-path 'test/invariant/*'` (the suite of
this target alone, same seed). Plain `forge coverage` fails with "Stack too deep" because coverage
turns the optimizer off, hence `--ir-minimum`; branch figures under `--ir-minimum` are approximate.

| File | Lines | Statements | Branches | Functions |
| --- | --- | --- | --- | --- |
| `src/AgentReputationAdapter.sol` | 98.63% (72/73) | 85.71% (78/91) | 50.00% (12/24) | 100.00% (14/14) |
| `src/ModelRegistry.sol` | 84.52% (142/168) | 80.57% (141/175) | 71.43% (15/21) | 79.07% (34/43) |
| `src/SecurityStaking.sol` | 96.46% (300/311) | 91.91% (352/383) | 71.83% (51/71) | 93.02% (40/43) |
| `src/interfaces/ModelHubSpec.sol` | 85.94% (55/64) | 86.92% (93/107) | 60.00% (6/10) | 82.61% (19/23) |
| `src/staking/BountyPool.sol` | 100.00% (18/18) | 100.00% (17/17) | 100.00% (6/6) | 100.00% (4/4) |

Coverage of the whole repository test suite was not measured in this target (it belongs to `reports`).
The registry's `*Page` views, `computeCommitHash`, `hashPushCommit` and the staking views
`computeCommitment`, `hashVerdict`, `currentTermsHash` are deliberately not called: the handlers build
every hash and digest themselves from the specification so the ghost is independent of the contracts.

## Remaining findings (informational, by design, no change made)

- INV-I1: tokens sent straight to `SecurityStaking` are not accounted (`balance - totalAccounted`
  equals the donations exactly) and no function can move them. This is the documented "no sweep, no
  rescue" rule; the invariant confirms donations never leak into credits.
- INV-I2: bounty rounding dust stays accounted in the contract and is not claimable. After every
  position is settled and every credit withdrawn, `totalAccounted == funded - paid` (asserted in the
  scripted test). The per-pool invariant shows the dust only ever favours the pool.
- INV-I3: a slashed position keeps its challenge record while every other ending zeroes it. This
  matches `ISecurityStaking`; the replay of the settling verdict against the slashed position is
  refused (`WrongState`), 0 of 67 attempts succeeded.
- INV-I4: a resolver can change its panel and fee recipient at any time; open positions keep the
  panel hash and fee recipient they snapshotted and are resolved with the old panel (asserted).

## Limits

- The ghost models and the mocks define "expected": the ERC-8004 registries and the dispute resolver
  are the repository's mocks, not the deployed imd.fun contracts.
- Fee-on-transfer, rebasing and reentrant tokens are not part of this suite; they are covered by
  `test/staking/**` (`HostileTokens.sol`, `AuditTokens.sol`).
- 32 runs of depth 64 is a small campaign. The seed is fixed, so the result is reproducible but is one
  sample; raising `FOUNDRY_INVARIANT_RUNS` / `FOUNDRY_INVARIANT_DEPTH` from the environment widens it
  without touching `foundry.toml`. That wider run was not performed here.

## Closure (target `remediation`)

- The seven invariants, the handlers and the two lifecycle tests were re-run unchanged on the
  remediated sources: `forge test --offline` passes them (see `docs/audit/remediation.md` for the
  run). INV-I1 to INV-I4 stay informational, by design.
- Whole-suite coverage no longer waits on tooling: plain `forge coverage --offline --report summary`
  compiles, and the measured figures are in `docs/audit/remediation.md`.
- Not done, stated plainly: the handlers do not call the three functions the remediation added
  (`resolveDisputeWithAward`, `claimPriority`, `withdrawFor`). Their conservation properties are
  covered by `testFuzz_SS04_AwardConservesExactly` and
  `testFuzz_SS07_WithdrawForNeverMovesAnotherAccountsCredit` in
  `test/staking/SecurityStakingRemediation.t.sol`, not by the stateful campaign. 
- The wider campaign was performed once, from the environment and without touching `foundry.toml`:
  `FOUNDRY_INVARIANT_RUNS=96 FOUNDRY_INVARIANT_DEPTH=128 forge test --offline --match-path "test/invariant/*"`
  (3 passed, 0 failed, 127 s) and the same settings on
  `test/staking/SecurityStakingInvariant.t.sol` (2 passed, 0 failed). It is still one seed.
