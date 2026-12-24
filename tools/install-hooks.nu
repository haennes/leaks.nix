#!/usr/bin/env nu
# Install the pre-push hook into a config repo.
#
# usage: install-hooks.nu [config-repo]   (default: git top-level)

def main [repo?: string] {
  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  let repo = if ($repo == null) { (git rev-parse --show-toplevel | str trim) } else { ($repo | path expand) }

  if ((($repo | path join ".git") | path type) != "dir") {
    error make { msg: $"install-hooks: not a git repo: ($repo)" }
  }

  let hook_dir = ($repo | path join ".git" "hooks")
  mkdir $hook_dir

  # the hook runs from a store path when leaks.nix comes from `nix run`. Without
  # a GC root, `nix gc` deletes that path and the hook silently dangles. Register
  # an indirect root (under .git, so it goes away with the repo).
  if ($script_dir | str starts-with "/nix/store/") {
    let store_path = ($script_dir | split row "/" | take 4 | str join "/")
    let root = ($repo | path join ".git" "leaks-gcroot")
    if (($root | path type) != null) { rm -f $root }
    let r = (^nix-store --add-root $root --indirect --realise $store_path | complete)
    if $r.exit_code != 0 {
      error make { msg: $"install-hooks: could not create GC root for ($store_path): ($r.stderr)" }
    }
    print $"GC root: ($root) -> ($store_path)"
  }

  ^ln -sfn ($script_dir | path join "pre-push.nu") ($hook_dir | path join "pre-push")

  print $"installed pre-push hook: ($hook_dir | path join "pre-push") -> ($script_dir | path join "pre-push.nu")"
  print ""
  print "next: configure the public repo URL"
  print $"  git -C \"($repo)\" config mockify.public-url <public config repo git URL>"
  print $"  git -C \"($repo)\" config mockify.public-branch public"
  print $"  git -C \"($repo)\" config mockify.publish always"
}
