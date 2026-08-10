#!/usr/bin/env nu
# Mockify: mirror a secrets tree with structurally identical mock content.
# Delegates to mockify.nix (pure Nix) and materializes the JSON map on disk.
#
# usage: mockify.nu <secrets-src-dir> <output-dir>

def nix-escape [s: string] {
  $s | str replace --all '\' '\\' | str replace --all '"' '\"'
}

def main [src: string, out: string] {
  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  let src = ($src | path expand)

  if (($src | path type) != "dir") {
    error make { msg: $"mockify: not a directory: ($src)" }
  }
  let mock_age = ($script_dir | path join "mock.age")
  if (($mock_age | path type) != "file") {
    error make { msg: $"mockify: missing ($mock_age)" }
  }

  let nixpkgs = ($env.LEAKS_NIXPKGS? | default "")
  let nixpkgs_arg = if $nixpkgs == "" { "" } else { $'nixpkgs = "(nix-escape $nixpkgs)";' }

  let nix_result = (
    nix eval --impure --json --expr $'import "(nix-escape ($script_dir | path join "mockify.nix"))" { src = "(nix-escape $src)"; ($nixpkgs_arg) }'
    | complete
  )
  if $nix_result.exit_code != 0 {
    error make { msg: $"mockify: nix eval failed (exit ($nix_result.exit_code)):\n($nix_result.stderr)" }
  }
  let map = ($nix_result.stdout | from json)

  rm -rf $out
  mkdir $out

  mut count = 0
  for row in ($map | transpose key value) {
    let rel = $row.key
    let content = $row.value
    mkdir ($out | path join ($rel | path dirname))
    if $content == "__MOCK_AGE__" {
      cp $mock_age ($out | path join $rel)
    } else {
      $content | save -f ($out | path join $rel)
    }
    $count += 1
  }

  print $"mockify: wrote ($count) files to ($out)"
}
