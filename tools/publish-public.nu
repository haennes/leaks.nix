#!/usr/bin/env nu
# Publish the mock-secrets mirror to the public config repo.
# Uses MOCKIFY_PUBLIC_URL / MOCKIFY_PUBLIC_BRANCH, or the repo's git config.
#
# usage: publish-public.nu [config-repo]   (default: git top-level)

def main [repo?: string] {
  let script_dir = ($env.CURRENT_FILE | path dirname)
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

  let work = (^mktemp -d | str trim)

  try {
    print "publish-public: mocking secrets..."
    nu ($script_dir | path join "mockify.nu") ($repo | path join "secrets") ($work | path join "mock-secrets")
    nu ($script_dir | path join "publish-tree.nu") ($work | path join "mock-secrets") $repo $public_url $public_branch
  } catch { |e|
    rm -rf $work
    error make { msg: $"publish-public: failed: ($e.msg)" }
  }

  rm -rf $work
}
