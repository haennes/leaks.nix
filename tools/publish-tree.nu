#!/usr/bin/env nu
# Assemble + push a public config repo from an already-mocked secrets tree.
# Pure git (no `nix eval`), so it also runs inside a Nix check sandbox.
#
# usage: publish-tree.nu <mock-secrets-dir> <config-repo> <public-url> [branch]
# debug: MOCKIFY_DEBUG=1 prints every command + subprocess result to stderr

def dbg [msg: string] {
  if ($env.MOCKIFY_DEBUG? == "1") {
    print -e $"publish-tree DEBUG: ($msg)"
  }
}

def main [
  mock_tree: string
  repo: string
  public_url: string
  public_branch: string = "public"
] {
  dbg $"entry: mock_tree=($mock_tree) repo=($repo) public_url=($public_url) public_branch=($public_branch)"
  let mock_tree = ($mock_tree | path expand)
  let repo = ($repo | path expand)
  dbg $"expanded: mock_tree=($mock_tree) repo=($repo)"

  if (($mock_tree | path type) != "dir") {
    error make { msg: $"publish-tree: not a directory: ($mock_tree)" }
  }
  if (($repo | path type) != "dir") {
    error make { msg: $"publish-tree: not a directory: ($repo)" }
  }

  let work = (^mktemp -d | str trim)
  dbg $"work=($work)"

  try {
    print "publish-tree: assembling public tree (tracked files only)..."
    let tree = ($work | path join "tree")
    mkdir $tree
    dbg $"tree=($tree)"

    let ls_out = (^git -C $repo ls-files -z -s | complete)
    dbg $"git ls-files exit=($ls_out.exit_code) stderr=($ls_out.stderr)"
    dbg $"git ls-files entries=[($ls_out.stdout | str replace (char nul) '|' --all)]"

    for entry in ($ls_out.stdout | split row (char nul) | where { |e| ($e | str length) > 0 }) {
      let parts = ($entry | split row (char tab))
      let meta = ($parts.0 | split row ' ')
      let mode = $meta.0
      let path = $parts.1
      dbg $"ls entry: mode=($mode) path=($path)"
      if $mode == "160000" {
        print $"publish-tree: skipping submodule ($path) [inlined mock replaces it]"
      } else {
        let dest = ($tree | path join $path)
        mkdir ($dest | path dirname)
        dbg $"copying tracked file: ($repo | path join $path) -> ($dest)"
        ^cp -P ($repo | path join $path) $dest
      }
    }

    rm -f ($tree | path join ".gitmodules")
    dbg "removed .gitmodules (if any)"

    let mock_dest = ($tree | path join "secrets")
    dbg $"copying mock secrets: ($mock_tree) -> ($mock_dest)"
    cp -r $mock_tree $mock_dest
    ^chmod -R u+w $tree
    dbg "tree assembled, listing:"
    dbg (^ls -laR $tree | str join "\n")

    print $"publish-tree: committing and pushing to ($public_url) on branch ($public_branch)..."

    let ts = (date now | format date "%Y-%m-%dT%H:%M:%S%z")
    dbg "git init"
    ^git -C $tree init -q
    dbg "git add -Af"
    ^git -C $tree add -Af
    dbg "git commit"
    ^git -C $tree -c user.name="mockify" -c user.email="mockify@localhost" -c commit.gpgsign=false commit -qm $"mock secrets mirror ($ts)"
    dbg "git remote add public"
    ^git -C $tree remote add public $public_url
    dbg $"git push -f public HEAD:($public_branch)"
    let push = (^git -C $tree push -f public $"HEAD:($public_branch)" | complete)
    dbg $"push exit=($push.exit_code)"
    dbg $"push stdout=($push.stdout)"
    dbg $"push stderr=($push.stderr)"
    if $push.exit_code != 0 {
      error make { msg: $"publish-tree: git push failed (exit ($push.exit_code)):\n($push.stderr)\n($push.stdout)" }
    }

    print "publish-tree: done"
  } catch { |e|
    dbg $"caught error msg=($e.msg)"
    rm -rf $work
    error make { msg: $e.msg, label: $e.label, span: $e.span }
  }

  dbg "cleaning up work dir"
  rm -rf $work
}
