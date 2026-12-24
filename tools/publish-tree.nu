#!/usr/bin/env nu
# Assemble + push a public config repo from an already-mocked secrets tree.
# Pure git (no `nix eval`), so it also runs inside a Nix check sandbox.
#
# The public tree is the config repo's COMMITTED HEAD (archive, never the
# working tree), with .git-crypt/ excluded. The mock secrets are inlined as
# secrets/ (this flattens the submodule away).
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
  # never let an inherited GIT_* variable (e.g. from a linked worktree or a git
  # hook) redirect the git calls below into the private repo
  hide-env -i GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_NAMESPACE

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
    print "publish-tree: exporting committed HEAD (.git-crypt excluded)..."
    let tree = ($work | path join "tree")
    mkdir $tree
    dbg $"tree=($tree)"

    let export = (^sh -c 'set -e; git -C "$1" archive --format=tar HEAD -- ":(exclude).git-crypt" | tar -x -C "$2"' sh $repo $tree | complete)
    dbg $"archive exit=($export.exit_code) stderr=($export.stderr)"
    if $export.exit_code != 0 {
      error make { msg: $"publish-tree: git archive failed (exit ($export.exit_code)):\n($export.stderr)" }
    }

    rm -f ($tree | path join ".gitmodules")
    dbg "removed .gitmodules (if any)"

    # the archive may have left an empty secrets/ (the submodule's gitlink);
    # replace it so the mock lands at secrets/ itself
    let mock_dest = ($tree | path join "secrets")
    rm -rf $mock_dest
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
