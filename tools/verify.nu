#!/usr/bin/env nu
# Verify: assert the mock tree mirrors the real tree (paths + .nix shape).
# Delegates to verify.nix (pure Nix).
#
# usage: verify.nu <real-secrets-dir> <mock-secrets-dir>

def nix-escape [s: string] {
  $s | str replace --all '\' '\\' | str replace --all '"' '\"'
}

def main [real: string, mock: string] {
  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  let real = ($real | path expand)
  let mock = ($mock | path expand)

  if (($real | path type) != "dir") {
    error make { msg: $"verify: not a directory: ($real)" }
  }
  if (($mock | path type) != "dir") {
    error make { msg: $"verify: not a directory: ($mock)" }
  }

  let nixpkgs = ($env.LEAKS_NIXPKGS? | default "")
  let nixpkgs_arg = if $nixpkgs == "" { "" } else { $'nixpkgs = "(nix-escape $nixpkgs)";' }

  let res = (
    nix eval --impure --json --expr $'import "(nix-escape ($script_dir | path join "verify.nix"))" { src = "(nix-escape $real)"; mock = "(nix-escape $mock)"; ($nixpkgs_arg) }'
    | from json
  )

  if $res.ok {
    print "verify: ok"
  } else {
    print -e "verify: FAILED"
    for e in $res.errors {
      print -e $e
    }
    exit 1
  }
}
