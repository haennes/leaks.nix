#!/usr/bin/env nu
# pre-push hook: publishes the mock-secrets mirror to the public config repo.
# git invokes this with: <remote-name> <remote-url> [refs on stdin]
#
# Config (in the private config repo):
#   git config mockify.public-url  <public repo git URL>   (required)
#   git config mockify.public-branch public                 (default: public)
#   git config mockify.publish      always|off              (default: always)
# Pushes to a remote named 'public' or to mockify.public-url are refused.

def dbg [msg: string] {
  if ($env.MOCKIFY_DEBUG? == "1") {
    print -e $"pre-push DEBUG: ($msg)"
  }
}

def main [remote_name?: string, remote_url?: string] {
  dbg $"entry: remote_name=($remote_name) remote_url=($remote_url)"
  dbg $"CURRENT_FILE=($env.CURRENT_FILE)"
  dbg $"PWD=($env.PWD)"

  # resolve the real location: git invokes this hook through a symlink in
  # .git/hooks/, so $env.CURRENT_FILE points there — publish-public.nu lives
  # next to the real file, it is NOT copied into .git/hooks.
  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  dbg $"script_dir=($script_dir)"

  let repo_root = (git rev-parse --show-toplevel | str trim)
  dbg $"repo_root=($repo_root)"

  # This hook mirrors the config repo's `secrets/` (a submodule or a dir).
  # The secrets repo itself has no `secrets/` subdir — pushing IT is a
  # private operation and must not be blocked by publish.
  let secrets_dir = ($repo_root | path join "secrets")
  let secrets_type = ($secrets_dir | path type)
  dbg $"secrets_dir=($secrets_dir) type=($secrets_type)"
  if $secrets_type != "dir" {
    print $"mockify: no secrets/ in ($repo_root); skipping publish (private secrets push)"
    exit 0
  }
  dbg "secrets dir present, continuing"

  let mode = (try { ^git config --get mockify.publish | str trim } catch { "" })
  let mode = if ($mode == "") { "always" } else { $mode }
  dbg $"mockify.publish=($mode)"

  # the private repo must never be pushed to the public side: refuse a push to a
  # remote named 'public' or to the configured public URL (this aborts the push)
  let public_url = (try { ^git config --get mockify.public-url | str trim } catch { "" })
  if ($remote_name == "public") or (($public_url != "") and ($remote_url == $public_url)) {
    error make { msg: $"mockify: refusing to push the private repo to the public side: remote '($remote_name)' url '($remote_url)'" }
  }

  if $mode == "always" {
    # publish on every push
  } else if $mode == "off" {
    print "mockify: publish disabled"
    exit 0
  } else {
    error make { msg: $"mockify: unknown or removed mockify.publish mode '($mode)' (only always|off)" }
  }

  dbg $"invoking publish-public.nu with repo=($repo_root)"
  nu ($script_dir | path join "publish-public.nu") $repo_root
  dbg "publish-public.nu returned"
}
