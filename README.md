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
| `.nix` (pure data) | `import`, then map leaves recursively: string → `"mock"`, int → `0`, float → `0.0`, bool → `false`, null → `null`, path → `"/tmp"`. Attrset keys and list lengths are preserved; the result is re-serialized to Nix source by a self-contained serializer (no nixpkgs). |
| `.age`             | a pre-encrypted agenix blob of the text `"mock"`, encrypted to a dedicated throwaway mock SSH keypair (`mock-ssh-key` / `mock-ssh-key.pub`). Anyone can `agenix -d -i tools/mock-ssh-key` and confirm it decrypts to `"mock"`. |
| any other file     | `"mock\n"` placeholder with the same name |

- `.nix` secrets must be pure data; functions or missing imports abort loudly.
- `builtins.readDir` recursion guarantees identical relative paths and directory
  structure. Git plumbing (`.git`) is excluded from both trees.

## Verification

`nix flake check` runs three real checks:

- `mockify` — pure build of the mock tree from `tests/fixture`, asserts the
  leaf mocks (`"mock"`, `0`, `0.0`, `false`, `null`, list shape) and that every
  `.age` mock is byte-identical to `tools/mock.age`.
- `publish` — builds a private config repo with a `secrets/` submodule and a
  bare public remote, runs `publish-tree.nu`, then asserts the public clone has
  no `.gitmodules`, no submodule, and no real secret bytes.
- `agenix-decrypt` — a NixOS VM test that runs the real `agenix` inside the VM
  (nested `nix` is impossible in a sandboxed builder) and decrypts the mock
  `.age` blob to `"mock"`.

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

Hook modes:

| `mockify.publish` | behavior |
| ----------------- | -------- |
| `always`          | publish on every push (default) |
| `public`          | publish only when pushing the `public` remote |
| `off`             | never publish |

## Notes

- The mock SSH keypair is intentionally public and throwaway — it exists only so
  mocks are provably fake.

---
# Used AI Tooling
*This project was developed with the assistance of opencode (an AI coding
assistant) during the build-out and debugging of the tooling, Nix checks, and
nushell ports.*
