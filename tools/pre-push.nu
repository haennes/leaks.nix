#!/usr/bin/env nu
# pre-push hook: publishes the mock-secrets mirror to the public config repo.
# git invokes this with: <remote-name> <remote-url> [refs on stdin]
#
# Config (in the private config repo):
#   git config mockify.public-url  <public repo git URL>   (required)
#   git config mockify.public-branch public                 (default: public)
#   git config mockify.publish      always|public|off       (default: always)

def main [remote_name?: string, remote_url?: string] {
  # resolve the real location: git invokes this hook through a symlink in
  # .git/hooks/, so $env.CURRENT_FILE points there — publish-public.nu lives
  # next to the real file, it is NOT copied into .git/hooks.
  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  let repo_root = (git rev-parse --show-toplevel | str trim)

  let mode = (try { ^git config --get mockify.publish | str trim } catch { "" })
  let mode = if ($mode == "") { "always" } else { $mode }

  if $mode == "always" {
    # publish on every push
  } else if $mode == "public" {
    if $remote_name != "public" {
      print $"mockify: skipping publish [remote '($remote_name)' != 'public']"
      exit 0
    }
  } else if $mode == "off" {
    print "mockify: publish disabled"
    exit 0
  } else {
    print -e $"mockify: unknown mockify.publish mode '($mode)'"
    exit 0
  }

  nu ($script_dir | path join "publish-public.nu") $repo_root
}
