# Vendored dependencies

Both libraries are committed as ordinary files (no git submodules, no `.gitmodules`,
no nested `.git` folders) so that a checkout builds offline without `forge install`.

| Library | Upstream | Release tag | Commit | Files vendored |
|---|---|---|---|---|
| `lib/openzeppelin-contracts` | https://github.com/OpenZeppelin/openzeppelin-contracts | `v5.7.0` | `cab19933c33c2ad1d4c7a84864a3601dddfd16f3` | `contracts/`, `LICENSE`, `package.json` |
| `lib/forge-std` | https://github.com/foundry-rs/forge-std | `v1.18.0` | `429be6ed31a005436cf769b5919680a53d3cefac` | `src/`, `LICENSE-APACHE`, `LICENSE-MIT` |

Source archives (GitHub release tarballs, sha256):

- `openzeppelin-contracts-5.7.0.tar.gz`: `b22c8372c556d64b4f7d614e06e555e181fda90b23f7389ab9e807a5cf59d942`
- `forge-std-1.18.0.tar.gz`: `b2a5b8d16e5b2885117025fd4b5b5c294c61fc0133080f8eb1095bb91867fadc`

Remappings (see `remappings.txt` in the repository root):

```
@openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/
forge-std/=lib/forge-std/src/
```

To upgrade, replace the folders above with the same paths from the new release tarball
and update this table. Do not use `forge install`, which would add a submodule.
