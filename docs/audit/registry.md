# ModelRegistry: adversarial review and repair

Target `audit-registry`, batch `implement-v2`. Scope: `src/ModelRegistry.sol`, reviewed against the
goal's objective, `docs/SPEC.md` section 3 and `src/interfaces/IModelRegistry.sol`.

**Outcome.** One low-severity finding was repaired in the contract (REG-01). **No critical, high or
medium finding was identified and none remains unresolved.** Four low/informational items remain
open by design or because the trust they depend on is outside the contract (REG-04, REG-05, REG-08,
REG-09) and one concerns tooling (REG-11). One interface/spec update is owed by another target
(section 6). This is a manual review by one automated reviewer in one pass plus tests; it is not a
proof, not an independent third-party audit, and the passing tests alone are not offered as
evidence that the contract is free of defects.

## 1. Reviewed sources

Trunk commit reviewed: `46ddee234ea484097b21717c3bbea32356045a07`.

| File | sha256 as reviewed | sha256 after repair |
|---|---|---|
| `src/ModelRegistry.sol` | `ddd738cf95fc7031ff8af6a88633b0ed220fad86e855ea80c277cab916151cd1` | `de30e9b2494d940ed56648424cca762e2751934da3c31cfb50738da1d24a2db3` |
| `src/interfaces/IModelRegistry.sol` | `9aaecb460da020439e421edbcaf984eba5fea980f9f67da08088dadb5c87abfc` | unchanged (out of scope) |
| `src/interfaces/ModelHubSpec.sol` | `b7cf205ebe0000561717d9febfed35ccf9140fb48b29111a615a41e2d5ea000b` | unchanged (out of scope) |
| `docs/SPEC.md` | `bbca841928e08657e5b661681d18355ef773565fbc0329a3295098f6bde7eb3e` | unchanged (out of scope) |

Dependencies read as used by the contract: OpenZeppelin Contracts `v5.7.0`
(`cab19933c33c2ad1d4c7a84864a3601dddfd16f3`, vendored, per `lib/VERSIONS.md`): `EIP712`,
`SignatureChecker`, `ECDSA`. Toolchain: forge 1.9.0, solc 0.8.38, `evm_version = cancun`,
optimizer 200 runs, `via_ir = false`. Tests: `test/registry/ModelRegistry.t.sol` (82 tests, landed
by target `registry`), `test/registry/ModelRegistryAudit.t.sol` (20 tests, added here),
`test/registry/RegistryWallets.sol`.

## 2. Threat assumptions

Attackers considered: any account or contract with no role; a relayer or mempool observer holding a
valid signature; a repository's hot maintainer acting against its cold owner; a former owner or
maintainer; a pending owner; a hostile ERC-1271 wallet holding a role (reentrancy, state-dependent
answers, gas use, malformed return data); the creator of a derived repository acting against its
base; a signer whose key also controls other wallets; a replay on another chain, another registry
deployment, another repository or an earlier role epoch.

Assumed, and **not** enforced by the contract (unavailable external trust):

- keccak256 is collision resistant and secp256k1 ECDSA is unforgeable.
- A role holder's key, or the code of a role-holding wallet, is what its controller intends. A
  compromised cold owner key is total loss of that repository; a compromised hot key can append
  commits until the owner rotates it. Nothing appended can be removed.
- Off-chain content (manifest, changelog, weights) is whatever the CID resolves to. The registry
  checks length bounds only.
- Readers resolve a slug to an owner themselves. A slug says nothing about who is behind it.
- Sepolia's chain id is stable; on a fork the domain separator follows `block.chainid`.

## 3. What was examined

Each line is a question from the brief, how it was answered, and the evidence. "Prevented by
contract" means the code makes the outcome unreachable under the assumptions of section 2.

| Area | Result | Evidence |
|---|---|---|
| Authorization bypass (push, role change, transfer) | Prevented by contract. `_isWriter` refuses the zero address, so an unset maintainer, an unknown repository and a failed `ecrecover` never match. Role functions compare `msg.sender` with the stored owner / pending owner only. | `test_Push_RevertNotWriter`, `test_BySig_RevertSignerNotWriter`, `test_SetMaintainer_OnlyOwner`, `test_Accept_RequiresPendingOwner`, `test_REG07_PendingOwnerHasNoPower`, `invariant_NoAuthorizationBypassNoOverwrite` |
| ERC-1271 reentrancy | Prevented by contract. The only external call is the `STATICCALL` in `SignatureChecker`, issued after all checks and before any write; no state anywhere can change inside it. | `test_ReentrantWallet_CallbackCannotChangeRoles`, `test_ReentrantWallet_CallbackCannotPush`, `test_REG01_InvalidateNonce_UnreachableFromSignatureCheck` |
| ERC-1271 revocation | Wallet-side revocation is honoured because validity is evaluated at execution. Registry-side revocation by the signer was incomplete: **REG-01, fixed.** | `test_ObservingWallet_SeesPreStateAndCanRevoke`, `test_Wallet_SignerRotationRevokesOldSignatures`, `test_REG01_*` |
| Replay across chain / registry / repository | Prevented by contract: EIP-712 domain (chain id, verifying contract) and `repoId` in the struct. | `test_BySig_NoCrossChainReplay`, `test_BySig_NoCrossRegistryReplay`, `test_BySig_NoCrossRepoReplay` |
| Replay across role epochs | Prevented by contract: `roleEpoch` is signed and grows on every `setMaintainer` and `acceptRepoOwnership`, never falls; a round trip of ownership or a re-appointed maintainer lands on a new epoch. Starting a transfer changes no role and no epoch, which is correct (the owner is still the owner). | `test_REG07_OwnershipRoundTripDoesNotReviveASignature`, `test_REG07_ReinstatedMaintainerDoesNotReviveASignature`, `testFuzz_BySig_AnyRoleChangeInvalidates` |
| Replay between wallets sharing a key | Prevented by contract: `signer` is a signed field. | `test_REG03_SameKeyTwoWallets_SignatureIsBoundToTheSignerAddress` |
| Nonce griefing | Not possible: a nonce moves only on its own signer's accepted push or its own `invalidateNonce` call. Failed relays, other signers, direct pushes and strangers do not move it. | `testFuzz_REG02_ThirdPartiesNeverMoveASignersNonce`, `test_REG01_InvalidateNonce_IsPerCallerAndPerRepo`, nonce accounting in `invariant_ReposHistoriesAndLineage` |
| Signed-field omission | None found. Signed: repository, parent, both strings (hashed), signer, nonce, deadline, role epoch; domain: name, version, chain, contract. The commit index is fixed by the parent; the relayer is deliberately free. | `testFuzz_BySig_AnySingleFieldChangeRejected`, `test_HashPushCommit_MatchesSpec` |
| Lineage cycles | Prevented by contract: a base must already exist and base/relation are written once in `createRepo`, so every edge points to an older repository. | `testFuzz_REG08_LineageIsAcyclicAndRooted`, `test_Create_CannotBeItsOwnBase`, lineage check in `invariant_ReposHistoriesAndLineage` |
| Missing bases | Prevented by contract: `BaseRepoNotFound`; a base created later is not linked retroactively. | `test_REG08_MissingBaseIsNeverLinkedRetroactively` |
| Parent races | Prevented by contract: the supplied parent must equal the head at execution; of two pushes on one head exactly one lands. | `test_REG06_OwnerAndMaintainerRace_ExactlyOneWins`, `test_REG06_PreSignedChainExecutesOnlyInOrder`, `testFuzz_Push_WrongParentAlwaysRefused` |
| Commit overwrite | Unreachable short of a keccak256 collision: the hash covers chain, registry, repository, parent and a per-repository index that only grows, and no function writes an existing commit. There is no explicit "slot empty" check; adding one would be dead code. | `testFuzz_REG10_SameContentEverywhere_NoHashRepeatsAndNothingIsRewritten`, `invariant_CommitsAreImmutable`, `overwrites` counter |
| Hidden global privileges | None. No owner, admin, pauser, proxy, `delegatecall`, `selfdestruct`, low-level call, assembly, payable function or fee in `src/ModelRegistry.sol` (source search and reading); the constructor takes no argument and stores nothing privileged. | `test_NoAdminSurface`; `grep -nE 'selfdestruct\|delegatecall\|assembly\|\.call\|payable' src/ModelRegistry.sol` returns nothing |

The audit tests were checked against deliberately broken copies of the contract (the source was
restored afterwards): making every non-zero account a writer, dropping the nonce from the digest,
dropping the role epoch from the digest, and not advancing `commitCount` each fail several of the
`REG` tests or invariants.

## 4. Findings

Severity is impact on the registry's stated guarantees under section 2's assumptions.

### REG-01 (low, fixed): a signer could not withdraw a signed push on its own

- **Issue.** A `PushCommit` signature stays executable until the head, the signer's nonce or the
  role epoch changes, or the deadline passes; the deadline may be `type(uint256).max`. The nonce
  only moved when a signed push was accepted. A maintainer that had handed out a signature it no
  longer wanted executed (wrong manifest, leaked to a relayer) had two ways out: append a different
  commit to the permanent history, or have the cold owner call `setMaintainer`. A sole owner had the
  first way or a role-epoch bump. On a dormant repository the signature stays live indefinitely.
- **Reproduction.** `test_REG01_SignerRevokesOutstandingPushWithoutColdKeyOrCommit`: the signature
  lands ten years after signing (first half of the test, inside a state snapshot).
- **Fix.** `ModelRegistry.invalidateNonce(bytes32 repoId) returns (uint256 newNonce)` and event
  `NonceInvalidated(repoId, signer, newNonce)`. It advances `nonces(repoId, msg.sender)` by one,
  reverts `RepoNotFound` for an unknown repository, writes nothing else and grants nothing. A caller
  reaches its own nonce only, so it is not a griefing lever.
- **Regression tests.** The five `test_REG01_*` tests, `testFuzz_REG02_*`, and the nonce accounting
  of the invariant suite.
- **Residual.** None in the contract. The function is not yet in `IModelRegistry` or `docs/SPEC.md`
  (section 6). Signers are still best served by short deadlines.

### REG-02 (informational, no change): third-party nonce griefing

Looked for, not found. Kept as `testFuzz_REG02_ThirdPartiesNeverMoveASignersNonce`.

### REG-03 (informational, no change): one key behind two wallets

Looked for, not found: the digest names the signer address.
`test_REG03_SameKeyTwoWallets_SignatureIsBoundToTheSignerAddress`.

### REG-04 (informational, open; external trust): an account with code is judged by its code

- **Issue.** `SignatureChecker` uses ECDSA when the signer has no code and ERC-1271 otherwise.
  Sepolia has EIP-7702: a role-holding EOA that delegates is from then on judged by the delegate's
  `isValidSignature`. If the delegate has none, the EOA's own ECDSA signatures stop being accepted
  by `pushCommitBySig` (fail closed; `pushCommit` still works). If the delegate approves loosely,
  so does the registry.
- **Reproduction.** `test_REG04_AccountWithCodeIsJudgedByItsCode` (code placed with `vm.etch`; the
  suite compiles for `cancun`, so a real 7702 authorization was not executed).
- **Status.** Not a contract defect and not fixable in it: this is the trust a role holder places
  in its wallet code. The same holds for any ERC-1271 wallet given a role.

### REG-05 (informational, open): a relayed push can be front-run

- **Issue.** Anyone may submit a signed push. A front-runner that copies it lands exactly the signed
  commit with the signer as author and gains nothing; the original relayer's transaction then
  reverts with `ParentMismatch`. A relayer that batches several calls atomically can have the batch
  reverted this way.
- **Reproduction.** `test_REG05_FrontRunLandsTheSameCommitAndOnlyThat`.
- **Status.** Prevented by contract: any change of content, author or count. Not prevented: the
  revert of the duplicate. Relayers should treat "head already equals the expected commit hash" as
  success (`computeCommitHash`, `headOf`).

### REG-06 (informational, no change): parent races and pre-signed chains

Looked for, not found. A chain of pushes signed in advance (nonce n, n+1, each on the predicted hash
of the one before) executes only in order. `test_REG06_*`.

### REG-07 (informational, no change): role-epoch replay and pending owners

Looked for, not found. `test_REG07_*`. Note for integrators: a pending owner set long ago can still
accept until the owner cancels with `transferRepoOwnership(repoId, address(0))`.

### REG-08 (low, open by design; external trust): lineage edges are unilateral claims

- **Issue.** Anyone can create a repository that names any existing repository as its base with any
  relation. The base's owner is not asked, and the base's derivative list grows without bound.
  `MERGE` records one base although a merge has several sources.
- **Reproduction.** `test_REG08_LineageClaimNeedsNoConsentAndGrantsNothing`.
- **Status.** Prevented by contract: cycles, dangling bases, later edits of an edge, any power of
  the child over the base, unbounded reads (`derivativesPage` returns at most 100 ids). Not
  prevented: a false or unwanted claim, and spam in a derivative list. The objective asks for
  permissionless slugs and no delete or blacklist, so there is no in-contract remedy; a Model Tree
  UI must filter by owner or by attestation.

### REG-09 (low, open by design; external trust): slugs can be squatted and front-run

- **Issue.** `createRepo` is first come, first served and `/` carries no namespace meaning. A slug
  seen in the mempool can be taken first, and `org/x` reserves nothing else under `org/`. Slugs such
  as `a/b` and `a//b` or `a/b.` variants are distinct repositories.
- **Reproduction.** `test_REG09_SlugFrontRunIsNotPrevented`.
- **Status.** Accepted in `docs/SPEC.md` ("Slugs can be squatted"). A commit-reveal for slugs would
  change the shared ABI and is not proposed here. Clients must show and pin the owner address or the
  `repoId`-to-owner binding, never the slug alone. Identity is unavailable external trust in a
  non-KYC registry.

### REG-10 (informational, no change): commit overwrite

Looked for, not found; see section 3. `testFuzz_REG10_*`, `invariant_CommitsAreImmutable`.

### REG-11 (informational, open; tooling, out of scope): coverage needs `--ir-minimum`

`forge coverage` without `--ir-minimum` does not compile under this `foundry.toml` ("stack too
deep" with the optimizer off), as the `registry` target already reported. `foundry.toml` is outside
this target's paths. Coverage in section 5 was measured with `--ir-minimum`.

### Hot key limits (design note, not a finding)

A maintainer can append any number of commits and can win every parent race against the owner. The
owner's remedy is `setMaintainer`; commits already appended stay, each with its `author`. Readers
that care should check `author` against the owner.

## 5. Checks run after the repair

All offline, from the repository root.

| Command | Outcome |
|---|---|
| `test -s docs/audit/registry.md && forge test --offline --match-path 'test/registry/*.t.sol'` | exit 0; 102 passed, 0 failed, 0 skipped in 7 suites (fuzz 256 runs; invariant campaign 32 runs x 64 calls, 2048 calls, 0 reverts) |
| `forge coverage --offline --ir-minimum --match-path 'test/registry/*.t.sol' --report summary` | 102 passed; `src/ModelRegistry.sol`: lines 100.00% (168/168), statements 100.00% (175/175), branches 100.00% (21/21), functions 100.00% (43/43) |
| `forge fmt --check src/ModelRegistry.sol test/registry` | exit 0 |
| `forge build --offline --sizes` | `ModelRegistry` runtime 10,188 bytes, initcode 10,693 bytes |
| `forge test --offline` (whole repository as checked out) | 190 passed, 0 failed in 10 suites |
| Four hand-made mutants of `src/ModelRegistry.sol` against `ModelRegistryAudit.t.sol` | each mutant failed 2 to 6 tests; source restored afterwards |

Not run: any deployment or broadcast; a real EIP-7702 delegation; static analysers (none are
vendored and none was installed); `forge coverage` without `--ir-minimum` (does not compile,
REG-11).

## 6. Repairs owed outside this target's paths

Nothing outside `src/ModelRegistry.sol`, `test/registry/**` and this file was changed.

1. `src/interfaces/IModelRegistry.sol` and `docs/SPEC.md` section 3.6 (target `spec` or
   `remediation`): add
   `function invalidateNonce(bytes32 repoId) external returns (uint256 newNonce);` (selector
   `0x234f0e3b`) and
   `event NonceInvalidated(bytes32 indexed repoId, address indexed signer, uint256 newNonce);`,
   with the rule "advances the caller's own nonce for an existing repository; `RepoNotFound`
   otherwise". Until then the function and the event exist on `ModelRegistry` only, like the three
   `*Page` views. The published ABI JSON must be generated from the contract, not from the
   interface.
2. `docs/SPEC.md`, off-chain guidance: relayers treat an already-landed commit as success (REG-05);
   clients bind slugs to owners (REG-09) and treat lineage as a claim (REG-08); a role-holding EOA
   that delegates under EIP-7702 is verified through its delegate (REG-04).
3. Coverage command of later targets: add `--ir-minimum` (REG-11).

`SecurityStaking` and `AgentReputationAdapter` use `commitExists` and `repoOfCommit` only; neither
is affected by the repair.

## 7. Residual status

| Id | Severity | Status |
|---|---|---|
| REG-01 | low | **closed**: fixed in `src/ModelRegistry.sol`; `invalidateNonce`, `NonceInvalidated` and the `*Page` views are now in `IModelRegistry` and SPEC 3.2 / 3.6 (target `remediation`) |
| REG-02, REG-03, REG-06, REG-07, REG-10 | informational | examined, no defect found, regression tests kept |
| REG-04 | informational | open; wallet-code trust, not fixable in the contract |
| REG-05 | informational | open; relayer-side handling |
| REG-08 | low | open by design; lineage is a claim |
| REG-09 | low | open by design; slug squatting |
| REG-11 | informational | **closed**: plain `forge coverage --offline --report summary` compiles and runs since target `remediation` (two test doubles took `string calldata` parameters the unoptimized code generator could not place) |

Unresolved critical findings: none. Unresolved high findings: none. Unresolved medium findings:
none. This statement rests on the review described above and is limited by it.

## Closure (target `remediation`)

- Section 6 item 1 is done: `IModelRegistry` declares `invalidateNonce`, `NonceInvalidated`,
  `repoIdsPage`, `derivativesPage` and `commitHashesPage`; the event is no longer declared a second
  time in the contract; SPEC 3.2 and 3.6 document them. Tests:
  `test/registry/ModelRegistryRemediation.t.sol` (`test_REG01_*`, `test_PageViewsThroughTheSharedInterface`,
  `test_SharedAbi_RegistryRemediationSelectors`). The selector of `invalidateNonce` is unchanged.
- Section 6 item 3 is not needed any more: coverage runs without `--ir-minimum` (REG-11).
- Section 6 item 2 (off-chain guidance for REG-04, REG-05, REG-08) is advice to relayers and
  clients and stays with this file; REG-09 is in SPEC section 9. These remain informational / low
  by design, with no contract change possible in an ownerless registry.
- `ModelRegistry` after remediation: 168/168 lines, 21/21 branches.
