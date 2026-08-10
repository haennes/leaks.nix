#!/usr/bin/env nu
# Publish the mock-secrets mirror to the public config repo.
# Uses MOCKIFY_PUBLIC_URL / MOCKIFY_PUBLIC_BRANCH, or the repo's git config.
#
# usage: publish-public.nu [config-repo]   (default: git top-level)

def nix-escape [s: string] {
  $s | str replace --all '\' '\\' | str replace --all '"' '\"'
}

# nixpkgs used for mocking function secrets. LEAKS_NIXPKGS wins; otherwise the
# config repo's own flake input `nixpkgs` is injected (the same nixpkgs its
# consumers evaluate against), so pushes still work when the hook runs outside
# the flake apps (no LEAKS_NIXPKGS in the git-hook environment).
def resolve-nixpkgs [repo: string] {
  if ($env.LEAKS_NIXPKGS? != null) {
    return $env.LEAKS_NIXPKGS
  }
  let p = nix-escape ($repo | path expand)
  let expr = 'builtins.toString (builtins.getFlake "path:' + $p + '").inputs.nixpkgs'
  try {
    return (nix eval --impure --raw --expr $expr | str trim)
  } catch {
    print -e $"publish-public: warning: could not resolve the flake's nixpkgs input at ($repo); function secrets will abort"
    return ""
  }
}

def main [repo?: string] {
  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  let repo = if ($repo == null) { (git rev-parse --show-toplevel | str trim) } else { ($repo | path expand) }

  if (($repo | path type) != "dir") {
    error make { msg: $"publish-public: not a directory: ($repo)" }
  }

  let cfg_url = (try { ^git -C $repo config --get mockify.public-url | str trim } catch { "" })
  let cfg_branch = (try { ^git -C $repo config --get mockify.public-branch | str trim } catch { "" })

  let public_url = if ($env.MOCKIFY_PUBLIC_URL? != null) { $env.MOCKIFY_PUBLIC_URL } else { $cfg_url }
  let public_branch = if ($env.MOCKIFY_PUBLIC_BRANCH? != null) { $env.MOCKIFY_PUBLIC_BRANCH } else { (if ($cfg_branch == "") { "public" } else { $cfg_branch }) }

  if ($public_url == "") {
    error make { msg: "publish-public: set mockify.public-url (git config) or MOCKIFY_PUBLIC_URL" }
  }

  $env.LEAKS_NIXPKGS = (resolve-nixpkgs $repo)

  let work = (^mktemp -d | str trim)

  try {
    print "publish-public: mocking secrets..."
    let mock = (nu ($script_dir | path join "mockify.nu") ($repo | path join "secrets") ($work | path join "mock-secrets") | complete)
    if $mock.exit_code != 0 {
      error make { msg: $"publish-public: mockify failed (exit ($mock.exit_code)):\n($mock.stderr)" }
    }
    let pub = (nu ($script_dir | path join "publish-tree.nu") ($work | path join "mock-secrets") $repo $public_url $public_branch | complete)
    if $pub.exit_code != 0 {
      error make { msg: $"publish-public: publish failed (exit ($pub.exit_code)):\n($pub.stderr)" }
    }
  } catch { |e|
    rm -rf $work
    error make { msg: $"publish-public: failed: ($e.msg)" }
  }

  rm -rf $work
}
