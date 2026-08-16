#!/usr/bin/env nu
# Mockify: mirror a secrets tree with structurally identical mock content.
# Delegates to mockify.nix (pure Nix) and materializes the JSON map on disk.
#
# usage: mockify.nu <secrets-src-dir> <output-dir>
# debug: MOCKIFY_DEBUG=1 prints every command + subprocess result to stderr

def dbg [msg: string] {
  if ($env.MOCKIFY_DEBUG? == "1") {
    print -e $"mockify DEBUG: ($msg)"
  }
}

def nix-escape [s: string] {
  $s | str replace --all '\' '\\' | str replace --all '"' '\"'
}

def main [src: string, out: string] {
  dbg $"entry: src=($src) out=($out)"
  let script_dir = ($env.CURRENT_FILE | path expand | path dirname)
  dbg $"script_dir=($script_dir)"
  let src = ($src | path expand)
  dbg $"src expanded=($src)"

  let src_type = ($src | path type)
  dbg $"src path type=($src_type)"
  if $src_type != "dir" {
    error make { msg: $"mockify: not a directory: ($src)" }
  }
  let mock_age = ($script_dir | path join "mock.age")
  dbg $"mock.age=($mock_age)"
  if (($mock_age | path type) != "file") {
    error make { msg: $"mockify: missing ($mock_age)" }
  }

  let nixpkgs = ($env.LEAKS_NIXPKGS? | default "")
  dbg $"LEAKS_NIXPKGS=($nixpkgs)"
  let nixpkgs_arg = if $nixpkgs == "" { "" } else { $'nixpkgs = "(nix-escape $nixpkgs)";' }
  dbg $"nixpkgs_arg=($nixpkgs_arg)"

  let expr = $'import "(nix-escape ($script_dir | path join "mockify.nix"))" { src = "(nix-escape $src)"; ($nixpkgs_arg) }'
  dbg $"nix expr=($expr)"
  let nix_result = (
    nix eval  --show-trace --impure --json --expr $expr
    | complete
  )
  dbg $"nix eval exit_code=($nix_result.exit_code)"
  dbg $"nix eval stdout=($nix_result.stdout)"
  dbg $"nix eval stderr=($nix_result.stderr)"
  if $nix_result.exit_code != 0 {
    error make { msg: $"mockify: nix eval failed (exit ($nix_result.exit_code)):\n($nix_result.stderr)" }
  }
  let result = ($nix_result.stdout | from json)
  let map = $result.tree
  dbg $"parsed ($map | columns | length) entries"

  rm -rf $out
  mkdir $out
  dbg $"cleaned+created out=($out)"

  mut count = 0
  for row in ($map | transpose key value) {
    let rel = $row.key
    let content = $row.value
    let dest = ($out | path join $rel)
    dbg $"writing rel=($rel) -> ($dest)"
    mkdir ($dest | path dirname)
    if $content == "__MOCK_AGE__" {
      dbg $"  .age file, copying mock.age"
      cp $mock_age $dest
    } else {
      dbg $"  content=$content"
      $content | save -f $dest
    }
    $count += 1
  }

  print $"mockify: wrote ($count) files to ($out)"
}
