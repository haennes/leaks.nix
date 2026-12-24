# leaks.nix — Mock Secrets Mirror for public nix dotfiles

Publish a fully mocked, structurally identical copy of your private `secrets/`
so Hydra (or any untrusted CI) can evaluate and build your NixOS config without
ever seeing a real secret byte.

## How it works

```
private config repo (secrets/ submodule)
        │  pre-push hook
        ▼
tools/mockify.nix ──> mock secrets tree (everything mocked, structure preserved)
        │
        ▼
tools/publish-tree.nu ──> public config repo (temp dir):
                          tracked files + inlined mock secrets/ dir,
                          .gitmodules dropped, no submodule
        │
        ▼
public remote `public` ──> Hydra public jobset (eval + build)
```

The public repo is assembled in a **fresh temp dir** from scratch every time, so
neither it nor its history ever contains real secret bytes.

## Mock rules

Recursive, applied to every file — zero real bytes copied:

| Input              | Mock |
| ------------------ | ---- |
| `.nix` (pure data) | `import`, then map leaves recursively: string → `"mock"`, int → `0`, float → `0.0`, bool → `false`, null → `null`, path → `"./mocked"`. Attrset keys and list lengths are preserved; the result is re-serialized to Nix source by a self-contained serializer (no nixpkgs). |
| `.nix` (function)  | functions stay functions: same named arguments (defaults keep their presence as `? null`) plus `...`, with the body being the mocked result of applying the real function with guessed inputs (`lib` → `nixpkgs.lib`, `pkgs` → nixpkgs packages, `config` → a mock config built from every `config.age.secrets.<name>.path` mention in the tree, with those secrets' `path = "./mocked"`; args with defaults skipped when applying). Requires a nixpkgs checkout (`nixpkgs=` / `LEAKS_NIXPKGS`, wired automatically through the flake apps and checks) when the function needs `lib`/`pkgs` — config-only functions need none. Unknown *required* arguments abort loudly. |
| `.age`             | a pre-encrypted agenix blob of the text `"mock"`, encrypted to a dedicated throwaway mock SSH keypair (`mock-ssh-key` / `mock-ssh-key.pub`). Anyone can `agenix -d -i tools/mock-ssh-key` and confirm it decrypts to `"mock"`. |
| any other file     | `"mock\n"` placeholder with the same name |

- Secrets `.nix` files must be pure data or functions with attrset destructuring
  (`{ lib, pkgs, ... }:` / `{ config, ... }:`). Function files are re-emitted
  **as functions** with the same named arguments (defaults keep their presence
  as `? null`) and `...`, so call sites keep working; the body is the result of
  applying the real function with guessed inputs (`lib` → nixpkgs.lib, `pkgs` →
  nixpkgs packages, `config` → mock config with every
  `config.age.secrets.<name>.path` mention set to `"./mocked"`, defaults honored) and
  then mocking it. Positional `config: ...` functions are detected from the file
  text and handled the same way (applied with the mock config, re-emitted as
  `config: ...`). Unknown required arguments or missing imports abort loudly
  (documented limitation).
- `builtins.readDir` recursion guarantees identical relative paths and directory
  structure. Git plumbing (`.git`) is excluded from both trees.

## Per-folder overrides: `.noleaks.nix`

A folder may contain a `.noleaks.nix` (committed in the private repo only, never
published) that overrides the default rules for that folder:

- `filename` / `foldername` — `alphabetize` (consecutive keys `a, b, …, z, aa,
  …`, files keep their extension) or `compact` (merge into one entry per file
  extension / one subfolder). `folder."<path>"` targets subfolders; `recurse`
  extends a setting below it. Settings cascade; the nearest definition wins.
- `replace` — literal string substitutions, either via inline
  `# leaks.nix replace start/with/end` blocks (the `from` content is real code,
  the `to` content is written as `#` comments, so the file stays valid Nix) or
  config pairs. A file with an applicable replacement ships its real text after
  substitution, verbatim.

Renamed/merged paths are auto-rewritten in the published copy so imports of
renamed files keep working. Full spec: `PLAN.noleaks.md`.

## Verification

`nix flake check` runs the following checks:

- `mockify` — pure build of the mock tree from `tests/fixture`, asserts the
  leaf mocks (`"mock"`, `0`, `0.0`, `false`, `null`, list shape) and that every
  `.age` mock is byte-identical to `tools/mock.age`.
- `noleaks` — pure build of the mock tree from `tests/fixture-noleaks`, asserts
  alphabetize/compact/replace/recurse behaviour and that `.noleaks.nix` files
  are never emitted; `verify.nix` covers the renamed/merged path mapping.
- `noleaks-fail` (VM) — compact groups with >1 replace block or differing
  schemas must abort loudly during mockify evaluation.
- `inject-nixpkgs` — asserts the push-hook's nixpkgs injection: the config
  repo's flake `nixpkgs` input (as pinned in `tests/fixture-config`'s
  lockfile, rev + narHash) is what the hook resolves and injects, and that
  mocking with it keeps function secrets as functions with mocked bodies.
  Runs the same assertions as the manual `nix eval --impure` variant.
- `publish` — builds a private config repo with a `secrets/` submodule and a
  bare public remote, runs `publish-tree.nu`, then asserts the public clone has
  no `.gitmodules`, no submodule, and no real secret bytes.
- `hook` (VM test) — installs the pre-push hook into a config repo, pushes to a
  public remote, and asserts the end-to-end publish works.
- `submodule` (VM test) — a freshly cloned config repo with an uninitialized
  then-initialized `secrets` submodule must publish identically.
- `agenix-decrypt` — a NixOS VM test that runs the real `agenix` inside the VM
  (nested `nix` is impossible in a sandboxed builder) and decrypts the mock
  `.age` blob to `"mock"`.
- `debug` (VM test) — `MOCKIFY_DEBUG=1` enables stderr trace lines in the
  nushell tools; unset they stay silent, output is identical, and debug output
  never masks a failure exit code.

These run in a NixOS VM whenever the chain spawns `nix eval` (nested `nix` is
impossible in a sandboxed builder).

## Usage

On the private config repo:

```sh
nix run github:haennes/leaks.nix#install-hooks
git config mockify.public-url <URL of the public config repo>
git config mockify.public-branch public      # optional, default: public
git config mockify.publish always            # optional, default: always
```

Push as usual. The pre-push hook regenerates the mock tree and force-pushes the
`public` branch of the public config repo. Manual run:

```sh
nix run github:haennes/leaks.nix#publish-public
```

### Function mocking needs nixpkgs — auto-injected

Mocking function secrets that use `lib`/`pkgs` (`{ lib, pkgs, ... }:`) needs a
nixpkgs checkout. Functions that only use `config` (e.g. reading
`config.age.secrets.<name>.path`) are guessed without nixpkgs. Priority:

1. `LEAKS_NIXPKGS` env var, if set (the flake apps set it to a pinned nixpkgs
   automatically).
2. Otherwise the hook resolves the *config repo's own* flake `nixpkgs` input
   via `builtins.getFlake` and injects it — so the mock is built against the
   same nixpkgs the secrets actually use. This is what happens when the hook
   runs from a plain git push (no `LEAKS_NIXPKGS` in the environment).

Hook modes:

| `mockify.publish` | behavior |
| ----------------- | -------- |
| `always`          | publish on every push (default); pushes to a remote named `public` or to `mockify.public-url` are refused |
| `off`             | never publish |

## Notes

- The mock SSH keypair is intentionally public and throwaway — it exists only so
  mocks are provably fake.

---
# Used AI Tooling
*This project was developed with the assistance of opencode (an AI coding
assistant) during the build-out and debugging of the tooling, Nix checks, and
nushell ports.*
