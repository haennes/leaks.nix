#!/usr/bin/env nu
# Assemble + push a public config repo from an already-mocked secrets tree.
# Pure git (no `nix eval`), so it also runs inside a Nix check sandbox.
#
# usage: publish-tree.nu <mock-secrets-dir> <config-repo> <public-url> [branch]

def main [
  mock_tree: string
  repo: string
  public_url: string
  public_branch: string = "public"
] {
  let mock_tree = ($mock_tree | path expand)
  let repo = ($repo | path expand)

  if (($mock_tree | path type) != "dir") {
    error make { msg: $"publish-tree: not a directory: ($mock_tree)" }
  }
  if (($repo | path type) != "dir") {
    error make { msg: $"publish-tree: not a directory: ($repo)" }
  }

  let work = (^mktemp -d | str trim)

  try {
    print "publish-tree: assembling public tree (tracked files only)..."
    let tree = ($work | path join "tree")
    mkdir $tree

    for entry in (^git -C $repo ls-files -z -s | split row (char nul) | where { |e| ($e | str length) > 0 }) {
      let parts = ($entry | split row (char tab))
      let meta = ($parts.0 | split row ' ')
      let mode = $meta.0
      let path = $parts.1
      if $mode == "160000" {
        print $"publish-tree: skipping submodule ($path) [inlined mock replaces it]"
      } else {
        mkdir ($tree | path join ($path | path dirname))
        ^cp -P ($repo | path join $path) ($tree | path join $path)
      }
    }

    rm -f ($tree | path join ".gitmodules")
    cp -r $mock_tree ($tree | path join "secrets")
    ^chmod -R u+w $tree

    print $"publish-tree: committing and pushing to ($public_url) on branch ($public_branch)..."

    let ts = (date now | format date "%Y-%m-%dT%H:%M:%S%z")
    git -C $tree init -q
    git -C $tree add -Af
    git -C $tree -c user.name="mockify" -c user.email="mockify@localhost" -c commit.gpgsign=false commit -qm $"mock secrets mirror ($ts)"
    git -C $tree remote add public $public_url
    git -C $tree push -f public $"HEAD:($public_branch)"

    print "publish-tree: done"
  } catch { |e|
    rm -rf $work
    error make { msg: $e.msg, label: $e.label, span: $e.span }
  }

  rm -rf $work
}
