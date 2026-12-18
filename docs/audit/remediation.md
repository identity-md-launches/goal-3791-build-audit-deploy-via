# Remediation record

Target `remediation` of batch `implement-v2`. It follows the three contract audits
(`registry.md`, `staking.md`, `adapter.md`), the invariant suite (`invariants.md`), the integration
suite (`integration.md`) and the deployment target (`docs/DEPLOY.md`). Each of those files now ends
with a "Closure" section that points back here.

Toolchain: forge 1.9.0, solc 0.8.38, vendored OpenZeppelin v5 and forge-std, `foundry.toml` and
`remappings.txt` untouched (`via_ir = false`, optimizer 200 runs, fuzz 256 runs, invariant 32 runs
at depth 64). Everything was run offline. Nothing was broadcast or deployed.

## 1. What was wrong when this target started

| # | Where it showed | What it was |
|---|---|---|
| R-1 | `forge coverage --offline --report summary` (this target's check) | Did not compile: `Stack too deep ... Variable headStart is 1 slot(s) too deep`. No coverage figure for the whole tree existed (`integration.md` open item, `registry.md` REG-11). |
| R-2 | `staking.md` SS-04, Medium, open | An auditor that front-runs its whistleblower with a challenge from a second address recovered 70% of its slashed stake; the whistleblower got nothing. |
| R-3 | `staking.md` SS-01, Medium, partly open | The fix (`stakeWithTerms`, `currentTermsHash`, `TermsChanged`) existed on the contract only, not in `ISecurityStaking` or SPEC. |
| R-4 | `staking.md` SS-02, SS-03 | Fixed in code, but SPEC 4.4 to 4.6 did not state the rules and one SPEC sentence was wrong. |
| R-5 | `staking.md` SS-07, Low | A credited contract that cannot call `withdraw` could never collect. |
| R-6 | `staking.md` SS-08, Info | SPEC 4.7 wrote a floor for `rewardDebt`; the code (correctly) rounds up. |
| R-7 | `registry.md` REG-01, Low | `invalidateNonce`, `NonceInvalidated` and the three `*Page` views were on `ModelRegistry` only, not in `IModelRegistry` or SPEC. |
| R-8 | `IModelRegistry.Repo.roleEpoch` comment | Said "+1 on every owner or maintainer change"; SPEC and code bump on every `setMaintainer` call and on an accepted transfer. |

`forge test --offline` itself passed before any change (410 tests, 0 failed). No test was failing,
skipped or suppressed; a search of `test/` and `script/` found no `vm.skip`, no excluded path and
no coverage exclusion in `foundry.toml`.

## 2. Fixes

### R-1 Coverage did not compile

Cause: `forge coverage` compiles without the optimizer. Two test doubles implemented ERC-8004
`giveFeedback` with four `string calldata` parameters, which take two stack slots each; the ABI
decoder for that signature does not fit the legacy code generator's stack.

Fix, in test sources only: `test/mocks/MockERC8004Reputation.sol` (`giveFeedback`) and
`test/adapter/AdapterMocks.sol` (`SilentReputation.giveFeedback`,
`ReentrantReputation.giveFeedback`) take `string memory`. The external ABI and the behaviour are
the same. No Foundry setting changed, `--ir-minimum` is not needed, no file is skipped.

Evidence: the check command exits 0 (section 4).

### R-2 SS-04: the panel names the whistleblower

Source: `src/SecurityStaking.sol`, `src/interfaces/ISecurityStaking.sol`,
`src/interfaces/ModelHubSpec.sol`, SPEC 4.6.

- `resolveDisputeWithAward(positionId, whistleblower, panelSigners, panelAgentIds, signatures)`:
  an upheld verdict over a new EIP-712 struct `DisputeAward(..., address whistleblower, bytes32 panelHash)`.
  The 70% share is credited to the account the panel names; the on-chain challenger receives its
  bond and nothing else; treasury 20% and dispute fee 10% are unchanged. It applies every rule of
  `resolveDispute` (state, oracle deadline, snapshotted panel, ascending seats, parties and their
  agents excluded, shared controllers counted once, threshold), and refuses a `whistleblower` that
  is zero, the auditor, or a seat signer of the snapshotted panel.
- `claimPriority(positionId, commitment)`: emits `PriorityClaimed` and nothing else, so a
  front-run whistleblower has an on-chain timestamp for a hidden evidence commitment.
- `hashAward(positionId, whistleblower)` is the digest to sign. It has its own type hash, so a
  `DisputeVerdict` signature is never an award and the reverse.

Effect: when the panel names the real whistleblower, the auditor and its second address pay in
stake + bond and get back the bond: the loss is 100% of the stake, not 30%.

Tests (`test/staking/SecurityStakingRemediation.t.sol`):
`test_SS04_PanelNamesWhistleblower_SelfChallengeRecoversNothing`,
`test_SS04_AwardToTheChallengerEqualsAPlainUpheldVerdict`,
`test_SS04_Award_ReturnsAccruedBountyToThePool`, `test_SS04_Award_RevertsOutsideAnOpenDispute`,
`test_SS04_Award_RefusesConflictedOrEmptyBeneficiary`,
`test_SS04_Award_KeepsEverySeatRuleOfResolveDispute`,
`test_SS04_Award_SignaturesBindTheNamedAccountAndTheType`,
`test_SS04_Award_CannotBeReplayedOnALaterRound`, `test_SS04_HashAward_IsTheDocumentedEip712Digest`,
`testFuzz_SS04_AwardConservesExactly`, `test_SS04_ClaimPriority_OnlyAgainstALiveChallengeAndNeverByAParty`,
`test_SS04_ClaimPriority_ChangesNothingAndWorksInBothLiveStates`.

Residual, rated Low and accepted: the contract cannot recognise a second address of the auditor.
The award depends on the panel learning of the front-run claim and judging it; a panel that signs
a plain `DisputeVerdict` for a self-challenge still pays the old way
(`test_Residual_SS04_SelfChallengeCapsTheLossAt30Percent` is kept as that baseline). This is the
trust the panel already holds over the slash itself. A dishonest panel majority gains nothing new:
it could already route a slash to itself by challenging through its own address.

### R-3 SS-01: pinned terms in the shared ABI

`stakeWithTerms`, `currentTermsHash` and `error TermsChanged(bytes32,bytes32)` are declared in
`ISecurityStaking` (the error is no longer declared in the contract) and specified in SPEC 4.4,
which tells front ends and integrations to stake through the pinned call. Plain `stake` is kept
because the goal names it; a caller of `stake` accepts whatever terms are live, and SPEC says so.
Tests: `test_SS01_PinnedStakeThroughTheSharedInterface`,
`test_SharedAbi_RemediationSelectorsAndTopics`; the existing `test_SS01_*` tests now expect
`ISecurityStaking.TermsChanged`.

### R-4 SS-02 / SS-03: SPEC follows the code

SPEC 4.4 and 4.5 state the `ConflictedSigner` entry rule of `stake` and `commitChallenge`; SPEC
4.6 lists the shared-controller case in step 3 and replaces the sentence that claimed distinct
seats are distinct identities. No code change; the existing `test_SS02_*`, `testFuzz_SS02_*` and
`test_SS03_*` tests are the evidence.

### R-5 SS-07: `withdrawFor`

`withdrawFor(account, token)` is callable by anyone and pays `account` its own credit. `withdraw`
and `withdrawFor` share one private routine. Tests:
`test_SS07_WithdrawFor_PaysTheCreditedAccountNotTheCaller`,
`test_SS07_WithdrawFor_RevertsWhenNothingIsCredited`,
`testFuzz_SS07_WithdrawForNeverMovesAnotherAccountsCredit`.

### R-6 SS-08

SPEC 4.7 writes `rewardDebt = ceil(amount * acc / 1e18)` and the zero floor of `pendingBounty`.
Evidence: existing `test_CheckpointRoundingNeverOverpays`.

### R-7 REG-01: registry interface

`IModelRegistry` declares `invalidateNonce`, `event NonceInvalidated`, `repoIdsPage`,
`derivativesPage`, `commitHashesPage`; SPEC 3.2 and 3.6 document them, including the
`MAX_PAGE_SIZE = 100` read bound. Selectors are unchanged. Tests
(`test/registry/ModelRegistryRemediation.t.sol`):
`test_REG01_InvalidateNonceThroughTheSharedInterface`, `test_REG01_InvalidateNonce_UnknownRepoReverts`,
`test_PageViewsThroughTheSharedInterface`, `test_SharedAbi_RegistryRemediationSelectors`.

### R-8

Comment in `IModelRegistry.Repo` corrected to match SPEC 3.4 and the code.

## 3. ABI changes a consumer must know

All additive; no existing selector, event topic or type hash changed.

| Contract | Added |
|---|---|
| `ISecurityStaking` | `stakeWithTerms(bytes32,address,uint256,bytes32)`, `currentTermsHash()`, `resolveDisputeWithAward(uint256,address,address[],uint256[],(uint256,bytes)[])`, `claimPriority(uint256,bytes32)`, `withdrawFor(address,address)`, `hashAward(uint256,address)`, `error TermsChanged(bytes32,bytes32)`, `event WhistleblowerAwarded(uint256,address,address,uint256)`, `event PriorityClaimed(uint256,uint32,address,bytes32)` |
| `IModelRegistry` | `invalidateNonce(bytes32)`, `repoIdsPage(uint256,uint256)`, `derivativesPage(bytes32,uint256,uint256)`, `commitHashesPage(bytes32,uint256,uint256)`, `event NonceInvalidated(bytes32,address,uint256)` |
| `ModelHubSpec` | `DISPUTE_AWARD_TYPEHASH`, `awardStructHash` |

Privileged surface: unchanged. `SecurityStaking` has the same four `onlyOwner` functions
(`setTreasury`, `addSupportedStablecoin`, `setDisputeResolver`, `tuneEconomicParams`) plus the
inherited `Ownable2Step` transfer and `renounceOwnership`. `ModelRegistry` and
`AgentReputationAdapter` have no owner. No pause, freeze, delist, ban, sweep or upgrade path
exists. The constructor arguments and `script/deploy/Deploy.s.sol` are unchanged, and no address,
key or deployment value was added anywhere.

Runtime size of `SecurityStaking` is 20,491 bytes (limit 24,576); `ModelRegistry` 10,188;
`AgentReputationAdapter` 7,838.

## 4. Checks run on the final tree

| Command | Result |
|---|---|
| `forge test --offline` | 23 suites, 431 tests passed, 0 failed, 0 skipped (410 before this target; 21 added) |
| `forge coverage --offline --report summary` | compiles; 431 passed, 0 failed; figures below |
| `test -s docs/audit/remediation.md && forge test --offline && forge coverage --offline --report summary` | exit 0 |
| `FOUNDRY_INVARIANT_RUNS=96 FOUNDRY_INVARIANT_DEPTH=128 forge test --offline --match-path "test/invariant/*"` | 3 passed, 0 failed |
| same settings, `--match-path test/staking/SecurityStakingInvariant.t.sol` | 2 passed, 0 failed |
| `forge build --offline --sizes` | builds; sizes above |

The 431 tests include the unit, fuzz (256 runs), invariant (32 runs, depth 64), integration and
deploy suites; none is filtered out by the default command.

### Coverage (`forge coverage --offline --report summary`, covered / total)

| File | Lines | Statements | Branches | Functions |
|---|---|---|---|---|
| `src/ModelRegistry.sol` | 168/168 | 175/175 | 21/21 | 43/43 |
| `src/SecurityStaking.sol` | 343/343 | 424/424 | 81/81 | 48/48 |
| `src/AgentReputationAdapter.sol` | 73/73 | 91/91 | 24/24 | 14/14 |
| `src/interfaces/ModelHubSpec.sol` (shared rules library) | 66/66 | 109/109 | 10/10 | 24/24 |
| `src/staking/BountyPool.sol` (bounty accounting library) | 18/18 | 17/17 | 6/6 | 4/4 |
| **Production scope (the five files above)** | **668/668 (100%)** | **816/816** | **142/142 (100%)** | **133/133** |
| `script/deploy/Deploy.s.sol` (not in the denominator) | 102/102 | 128/128 | 24/24 | 17/17 |

The production denominator is every file under `src/` that contains code; the other files under
`src/interfaces/` are interfaces without code. Tests, mocks, the deploy script and `lib/` are left
out of the denominator and nothing else is. The tool's own "Total" row (2661/2903 lines, 433/602
branches) also counts test helpers, handlers and mocks and is not the project figure. An lcov run
of the same build listed no unhit line and no unhit branch in any `src/` file.

## 5. Status of every earlier finding

| Finding | Severity | Status |
|---|---|---|
| SS-01 | Medium | Closed (R-3) |
| SS-02 | Medium | Closed earlier in code; SPEC closed (R-4) |
| SS-03 | Medium | Closed earlier in code; SPEC closed (R-4) |
| SS-04 | Medium | Closed (R-2); residual panel-attribution trust, Low, accepted |
| SS-05 | Low | Accepted: specified behaviour, rests on panel liveness |
| SS-06 | Low | Accepted: specified bounty timing |
| SS-07 | Low | Closed (R-5) |
| SS-08 | Info | Closed (R-6) |
| SS-09, SS-10, SS-11 | Info | Accepted, unchanged |
| REG-01 | Low | Closed (R-7) |
| REG-02, 03, 06, 07, 10 | Info | No defect, regression tests kept |
| REG-04, REG-05 | Info | Accepted: wallet-code trust and relayer handling, off chain |
| REG-08, REG-09 | Low | Accepted by design: lineage is a claim, slugs are first come |
| REG-11 | Info | Closed (R-1) |
| Adapter F-1, F-3, F-4, F-6 to F-9 | n/a | Verified compliant, unchanged |
| Adapter F-2, F-5 | Info | Accepted by design |
| INV-I1 to INV-I4 | Info | By design, unchanged |
| INT-R1, INT-R3 | Info | Unchanged |
| INT-R2 | Low | Handled by `Deploy.verify` (target `deployment`) |
| Integration coverage open item | n/a | Closed (R-1) |
| DEPLOY D-1, D-2, D-4 | n/a | Handled by `Deploy.verify` / `check` |
| DEPLOY D-3 | Info | Open, cannot be closed here: `foundry.toml` does not pin `solc` and this target may not edit it |

Unresolved critical: 0. Unresolved high: 0. Unresolved medium: 0.

## 6. What is left, stated plainly

- The SS-04 fix moves the attribution decision to the panel; it does not make a self-challenge
  detectable on chain. Front ends should show `PriorityClaimed` events to the panel.
- Plain `stake` remains callable without pinned terms (SS-01); integrations should use
  `stakeWithTerms`.
- The stateful invariant handlers do not call `resolveDisputeWithAward`, `claimPriority` or
  `withdrawFor`; these are covered by unit and fuzz tests only.
- The dispute resolver and ERC-8004 registries in every test are this repository's mocks, not the
  deployed imd.fun contracts.
- D-3 (compiler not pinned in `foundry.toml`) needs a configuration change outside this target.
- ABI JSON, the gas report and the deployment itself belong to later targets; the published ABI
  must be regenerated because the interfaces grew.
- These reviews were done by the same pipeline that wrote the code; they are not an independent
  audit.
