# Shared helpers for mockify.nix and verify.nix.
#
# Usage:
#   lib = import ./lib.nix { inherit toolName; };
#   lib.unique [ ... ]

{ toolName, nixpkgs ? null, system ? builtins.currentSystem }:

let
  inherit (builtins)
    length concatMap elemAt genList elem;

  # no builtins.unique on this Lix: dedup by tracking seen values
  unique = xs: let n = length xs; in
    concatMap (i:
      let x = elemAt xs i;
          seen = genList (j: elemAt xs j) i;
      in if elem x seen then [ ] else [ x ])
    (genList (i: i) n);

  # -- nixpkgs bootstrap ----------------------------------------------------
  hasNixpkgs = nixpkgs != null && nixpkgs != "";
  pkgsSet = if hasNixpkgs then import nixpkgs { inherit system; } else null;
  nixpkgsLib = if hasNixpkgs then pkgsSet.lib else null;

in {
  inherit toolName unique hasNixpkgs pkgsSet nixpkgsLib;
}
