# Verify: assert the mock tree mirrors the real tree.
# Checks:
#   - identical relative paths
#   - every .nix file has identical structural shape (attrset keys, list lengths, leaf types)
#   - every function .nix file keeps its signature (named args + default-presence)
#
# Function .nix files are applied with the same guessed named inputs as
# mockify (lib -> nixpkgs.lib, pkgs -> nixpkgs packages) before result-shape
# comparison, so real and mock are compared both as callable functions and at
# the value a consumer sees.
#
# Usage:
#   nix eval --impure --json -f ./verify.nix \
#     --argstr src /abs/path/to/real/secrets \
#     --argstr mock /abs/path/to/mock/secrets
#   nix eval --impure --json -f ./verify.nix \
#     --argstr src /abs/path/to/real/secrets \
#     --argstr mock /abs/path/to/mock/secrets \
#     --argstr nixpkgs /nix/store/...-nixpkgs
#
# Output: { ok = <bool>, errors = [ ... ] }

{ src, mock, nixpkgs ? null, system ? builtins.currentSystem }:

let
  inherit (builtins)
    readDir attrNames isAttrs isList isString isInt isFloat isBool isFunction length
    concatMap filter sort lessThan toJSON abort substring functionArgs listToAttrs map;

  hasNixpkgs = nixpkgs != null && nixpkgs != "";
  pkgsSet = if hasNixpkgs then import nixpkgs { inherit system; } else null;
  nixpkgsLib = if hasNixpkgs then pkgsSet.lib else null;

  applyFn = f:
    let args = functionArgs f;
        required = filter (n: !args.${n}) (attrNames args);
        guess = n:
          if n == "lib" then nixpkgsLib
          else if n == "pkgs" then pkgsSet
          else abort "verify: secrets function requires unknown argument '${n}' (guessed by name: lib -> nixpkgs.lib, pkgs -> nixpkgs packages)";
    in f (listToAttrs (map (n: { name = n; value = guess n; }) required));

  apply = v: if isFunction v then applyFn v else v;

  shapeOf = v:
    if isAttrs v then { kind = "attrs"; keys = map (n: [ n (shapeOf v.${n}) ]) (attrNames v); }
    else if isList v then { kind = "list"; len = length v; elems = map shapeOf v; }
    else if isFunction v then
      { kind = "function"; args = map (n: { name = n; defaulted = (functionArgs v).${n}; }) (attrNames (functionArgs v)); }
    else if isString v then { kind = "string"; }
    else if isInt v then { kind = "int"; }
    else if isFloat v then { kind = "float"; }
    else if isBool v then { kind = "bool"; }
    else if v == null then { kind = "null"; }
    else { kind = "unknown"; };

  isExt = ext: name:
    let l = builtins.stringLength name; e = builtins.stringLength ext; in
    l >= e + 1 && substring (l - e) e name == ext;

  asPath = p: if builtins.isString p then builtins.toPath p else p;

  tree = dir: rel:
    let entries = readDir dir;
    in concatMap (name:
      if name == ".git" then [ ]
      else let p = builtins.toPath "${toString dir}/${name}"; r = if rel == "" then name else rel + "/" + name; in
        if entries.${name} == "directory" then tree p r
        else [ r ]
    ) (attrNames entries);

  real = asPath src;
  mocks = asPath mock;

  realPaths = sort lessThan (tree real "");
  mockPaths = sort lessThan (tree mocks "");

  nixFiles = filter (p: isExt ".nix" p) realPaths;

  checkShape = p:
    let r = import (builtins.toPath "${toString real}/${p}");
        m = import (builtins.toPath "${toString mocks}/${p}");
        sigErr =
          if !isFunction r && !isFunction m then [ ]
          else if shapeOf r == shapeOf m then [ ]
          else [ "signature mismatch: ${p}" ];
        shapeErr = if shapeOf (apply r) == shapeOf (apply m) then [ ] else [ "shape mismatch: ${p}" ];
    in sigErr ++ shapeErr;

  shapeErrors = concatMap checkShape nixFiles;

  pathErrors =
    if realPaths == mockPaths then [ ]
    else [ "path mismatch: real=${toJSON realPaths} mock=${toJSON mockPaths}" ];

  errors = pathErrors ++ shapeErrors;

in { ok = errors == [ ]; inherit errors; }
