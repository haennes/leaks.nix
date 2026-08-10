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
  ^ln -sfn ($script_dir | path join "pre-push.nu") ($hook_dir | path join "pre-push")

  print $"installed pre-push hook: ($hook_dir | path join "pre-push") -> ($script_dir | path join "pre-push.nu")"
  print ""
  print "next: configure the public repo URL"
  print $"  git -C \"($repo)\" config mockify.public-url <public config repo git URL>"
  print $"  git -C \"($repo)\" config mockify.public-branch public"
  print $"  git -C \"($repo)\" config mockify.publish always"
}
