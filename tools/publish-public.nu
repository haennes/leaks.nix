#!/usr/bin/env nu
# Publish the mock-secrets mirror to the public config repo.
# Uses MOCKIFY_PUBLIC_URL / MOCKIFY_PUBLIC_BRANCH, or the repo's git config.
#
# usage: publish-public.nu [config-repo]   (default: git top-level)
# debug: MOCKIFY_DEBUG=1 prints every command + subprocess result to stderr

def dbg [msg: string] {
  if ($env.MOCKIFY_DEBUG? == "1") {
    print -e $"publish-public DEBUG: ($msg)"
  }
}

def nix-escape [s: string] {
  $s | str replace --all '\' '\\' | str replace --all '"' '\"'
}

# nixpkgs used for mocking function secrets. LEAKS_NIXPKGS wins; otherwise the
# config repo's own flake input `nixpkgs` is injected (the same nixpkgs its
# consumers evaluate against), so pushes still work when the hook runs outside
# the flake apps (no LEAKS_NIXPKGS in the git-hook environment).
def resolve-nixpkgs [repo: string] {
  if ($env.LEAKS_NIXPKGS? != null) {
    dbg $"resolve-nixpkgs: using LEAKS_NIXPKGS=($env.LEAKS_NIXPKGS)"
    return $env.LEAKS_NIXPKGS
  }
  let p = nix-escape ($repo | path expand)
  let expr = 'builtins.toString (builtins.getFlake "path:' + $p + '").inputs.nixpkgs'
  dbg $"resolve-nixpkgs: expr=($expr)"
  try {
    let out = (nix eval --impure --raw --expr $expr | complete)
    dbg $"resolve-nixpkgs: exit=($out.exit_code) stdout=($out.stdout) stderr=($out.stderr)"
    if $out.exit_code != 0 {
      print -e $"publish-public: warning: could not resolve the flake's nixpkgs input at ($repo); function secrets will abort"
      return ""
    }
    return ($out.stdout | str trim)
  } catch {
    print -e $"publish-public: warning: could not resolve the flake's nixpkgs input at ($repo); function secrets will abort"
    return ""
  }
}

def main [repo?: string] {
  # see publish-tree.nu: inherited GIT_* variables must not redirect git
  hide-env -i GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_NAMESPACE

  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  dbg $"entry: repo=($repo) CURRENT_FILE=($env.CURRENT_FILE) script_dir=($script_dir)"
  let repo = if ($repo == null) { (git rev-parse --show-toplevel | str trim) } else { ($repo | path expand) }
  dbg $"resolved repo=($repo)"

  if (($repo | path type) != "dir") {
    error make { msg: $"publish-public: not a directory: ($repo)" }
  }

  # the public tree is the latest committed HEAD of the config repo and of
  # secrets/; uncommitted working-tree changes are ignored
  let sec_dir = ($repo | path join "secrets")
  if (($sec_dir | path type) != "dir") {
    error make { msg: $"publish-public: no secrets/ directory in ($repo)" }
  }

  let cfg_url = (try { ^git -C $repo config --get mockify.public-url | str trim } catch { "" })
  let cfg_branch = (try { ^git -C $repo config --get mockify.public-branch | str trim } catch { "" })
  dbg $"git config: public-url=($cfg_url) public-branch=($cfg_branch)"

  let public_url = if ($env.MOCKIFY_PUBLIC_URL? != null) { $env.MOCKIFY_PUBLIC_URL } else { $cfg_url }
  let public_branch = if ($env.MOCKIFY_PUBLIC_BRANCH? != null) { $env.MOCKIFY_PUBLIC_BRANCH } else { (if ($cfg_branch == "") { "public" } else { $cfg_branch }) }
  dbg $"public_url=($public_url) public_branch=($public_branch)"

  if ($public_url == "") {
    error make { msg: "publish-public: set mockify.public-url (git config) or MOCKIFY_PUBLIC_URL" }
  }

  $env.LEAKS_NIXPKGS = (resolve-nixpkgs $repo)
  dbg $"LEAKS_NIXPKGS set to=($env.LEAKS_NIXPKGS)"

  let work = (^mktemp -d | str trim)
  dbg $"work dir=($work)"

  try {
    # mock from the committed secrets HEAD, never from the working tree
    let src = ($work | path join "secrets-src")
    mkdir $src
    let ex = (^sh -c 'set -e; git -C "$1" archive --format=tar HEAD | tar -x -C "$2"' sh $sec_dir $src | complete)
    if $ex.exit_code != 0 {
      error make { msg: $"publish-public: exporting secrets HEAD failed:\n($ex.stderr)" }
    }

    print $"publish-public: mocking secrets... ($script_dir)"
    dbg $"running: nu ($script_dir | path join 'mockify.nu') ($src) ($work | path join 'mock-secrets')"
    let mock = (nu ($script_dir | path join "mockify.nu") $src ($work | path join "mock-secrets") | complete)
    dbg $"mockify exit=($mock.exit_code)"
    dbg $"mockify stdout=($mock.stdout)"
    dbg $"mockify stderr=($mock.stderr)"
    if $mock.exit_code != 0 {
      error make { msg: $"publish-public: mockify failed (exit ($mock.exit_code)):\n($mock.stderr)" }
    }

    print "publish-public: publishing tree..."
    dbg $"running: nu ($script_dir | path join 'publish-tree.nu') ($work | path join 'mock-secrets') ($repo) ($public_url) ($public_branch)"
    let pub = (nu ($script_dir | path join "publish-tree.nu") ($work | path join "mock-secrets") $repo $public_url $public_branch | complete)
    dbg $"publish-tree exit=($pub.exit_code)"
    dbg $"publish-tree stdout=($pub.stdout)"
    dbg $"publish-tree stderr=($pub.stderr)"
    if $pub.exit_code != 0 {
      error make { msg: $"publish-public: publish failed (exit ($pub.exit_code)):\n($pub.stderr)" }
    }
  } catch { |e|
    dbg $"caught error msg=($e.msg)"
    rm -rf $work
    error make { msg: $"publish-public: failed: ($e.msg)" }
  }

  dbg "cleaning up work dir"
  rm -rf $work
}
