# Target `registry` (batch implement-v2): result

## Changed paths
- `src/ModelRegistry.sol`: the deployable contract (new).
- `test/registry/ModelRegistry.t.sol`: 82 unit and fuzz tests in five suites (new).
- `test/registry/RegistryWallets.sol`: test-only ERC-1271 wallets: scripted, reentrant, observing/revoking (new).
- `test/registry/README.md`: this file.

Nothing outside the target's scope was changed. `foundry.toml`, `remappings.txt`, `lib/`, the shared
interfaces and the shared mocks are untouched.

## Implemented behaviour (docs/SPEC.md section 3)
- `ModelRegistry is IModelRegistry, EIP712("ModelRegistry","1")`, `constructor()` without arguments.
  No global owner, admin, pause, upgrade, delete, blacklist or fee; not payable.
- `createRepo`: slug rule, repo id, relation/base rule from `ModelHubSpec`; BASE takes no base, FINETUNE,
  QUANTIZED, ADAPTER and MERGE need an existing one; relation and base are written once. Check order as in 3.3.
- Roles: cold owner and optional hot maintainer; `transferRepoOwnership` / `acceptRepoOwnership` two-step
  (zero cancels, accept clears the maintainer); `setMaintainer` always bumps `roleEpoch`.
- `pushCommit`: linear append-only history, `parentHash` must be the head, CID 1..128 bytes, changelog 0..256
  bytes, commit hash from `ModelHubSpec.commitHash` (chain, registry, repo, parent, index, content).
- `pushCommitBySig`: EIP-712 `PushCommit` checked with OZ `SignatureChecker` (ECDSA or ERC-1271). The signer
  must be a writer when the push executes; the digest binds repo, parent, content, signer, the signer's
  per-repository nonce, deadline, role epoch, chain and contract. Check order as in 3.6; the ERC-1271
  STATICCALL runs after all checks and before any write.
- Views of the shared ABI, plus three bounded additions that are not in `IModelRegistry`:
  `repoIdsPage`, `derivativesPage`, `commitHashesPage` (`offset`, `limit`, at most `MAX_PAGE_SIZE = 100` ids).

### Choices the spec leaves open
- `getRepo`, `slugOf`, `computeCommitHash`, `hashPushCommit` revert `RepoNotFound` for an unknown repository;
  `getCommit` reverts `CommitNotFound`; the `*At` views revert `IndexOutOfBounds`. Count, head, epoch, nonce,
  `repoOfCommit` and `isRepoWriter` return zero/false for unknown ids.
- String length bounds are compared on calldata against the `ModelHubSpec` constants (not through
  `ModelHubSpec.isValidManifestCID/isValidChangelogURI`, which would first copy an oversized string to memory).
  A fuzz test asserts both agree.
- There is no explicit "commit already exists" revert: the hash covers repo, parent and index, so a repeat is
  not reachable and such a branch could not be tested. `IModelRegistry` has no error for it either.

## Checks run and their outcome
| Command | Outcome |
|---|---|
| `test -s src/ModelRegistry.sol && test -s test/registry/ModelRegistry.t.sol && forge test --offline --match-path 'test/registry/*.t.sol'` | exit 0, 82 passed, 0 failed, 0 skipped (5 suites, fuzz 256 runs each) |
| `forge coverage --offline --ir-minimum --match-path 'test/registry/*.t.sol' --report summary` | 82 passed; `src/ModelRegistry.sol`: lines 100.00% (164/164), statements 100.00% (172/172), branches 100.00% (21/21), functions 100.00% (42/42) |
| `forge coverage --offline --match-path 'test/registry/*.t.sol' --report summary` (no `--ir-minimum`) | does not compile: "Stack too deep ... Variable headStart is 1 slot(s) too deep" with the optimizer off. Not caused by a test failure; see findings. |
| `forge fmt --check src/ModelRegistry.sol test/registry` | exit 0 |
| `forge build --offline --sizes` | `ModelRegistry` runtime 10,047 bytes (14,529 below the EIP-170 limit) |

Not run: the whole-repository `forge test --offline` (other targets' suites), any deployment or broadcast.

Uncovered paths in `src/ModelRegistry.sol`: none reported by the coverage run above.

## What the tests exercise
All five relations and their base rules, self-base, duplicate and malformed slugs (including 50 kB), relation
out of range, Model Tree enumeration, absent admin selectors, role rotation and two-step transfer with every
unauthorised caller, epoch monotonicity (fuzz), root/parent boundaries, stale-parent forks, foreign-repo
parents, string bounds (unit and fuzz), commit immutability, fuzzed mixed histories (owner/maintainer,
direct/signed), signature expiry boundary, substitution of every signed field, replay across repo, registry,
chain, nonce and epoch, malformed and malleable signatures, ERC-1271 wallets (owner, maintainer, signer
rotation, wrong magic, revert, short and empty return, 2.4 kB signature), wallets that reenter during the
check (role change, direct push, signed push) and a wallet that observes pre-state and revokes.

## Remaining findings
- Coverage needs `--ir-minimum` with this configuration (`via_ir = false`): with the optimizer off the legacy
  code generator runs out of stack. I did not isolate which contract trips it. Whoever owns the coverage
  step (`remediation`: `forge coverage --offline --report summary`) should expect to add `--ir-minimum`
  or change code; `foundry.toml` is out of this target's scope.
- Under `--ir-minimum`, `block.chainid` read before `vm.chainId` can be re-read afterwards; tests that switch
  chains should use `vm.getChainId()` (done here).
- The three `*Page` views and `MAX_PAGE_SIZE` are extra ABI not listed in `docs/SPEC.md`; the spec owner may
  want to document them.
- An EOA that later gains code (EIP-7702) is checked through ERC-1271 from then on; that is `SignatureChecker`'s
  behaviour and is not tested here (`evm_version = cancun`).

## Prerequisites that prevented completion
None.

## Addendum: target `audit-registry`

`ModelRegistryAudit.t.sol` holds the regression tests (`test_REG..`, `testFuzz_REG..`) and the stateful
invariant suite of the adversarial review. The findings, the one contract repair
(`ModelRegistry.invalidateNonce`) and the residual items are in `docs/audit/registry.md`. With it the
registry suite is 102 tests in 7 suites.
