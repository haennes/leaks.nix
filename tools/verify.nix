# Verify: assert the mock tree mirrors the real tree.
# Checks:
#   - identical relative paths
#   - every .nix file has identical structural shape (attrset keys, list lengths, leaf types)
#
# Usage:
#   nix eval --impure --json -f ./verify.nix \
#     --argstr src /abs/path/to/real/secrets \
#     --argstr mock /abs/path/to/mock/secrets
#
# Output: { ok = <bool>, errors = [ ... ] }

{ src, mock }:

let
  inherit (builtins)
    readDir attrNames isAttrs isList isString isInt isFloat isBool length
    concatMap filter sort lessThan toJSON abort substring;

  shapeOf = v:
    if isAttrs v then { kind = "attrs"; keys = map (n: [ n (shapeOf v.${n}) ]) (attrNames v); }
    else if isList v then { kind = "list"; len = length v; elems = map shapeOf v; }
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
    let r = shapeOf (import (builtins.toPath "${toString real}/${p}")); m = shapeOf (import (builtins.toPath "${toString mocks}/${p}"));
    in if r == m then [ ] else [ "shape mismatch: ${p}" ];

  shapeErrors = concatMap checkShape nixFiles;

  pathErrors =
    if realPaths == mockPaths then [ ]
    else [ "path mismatch: real=${toJSON realPaths} mock=${toJSON mockPaths}" ];

  errors = pathErrors ++ shapeErrors;

in { ok = errors == [ ]; inherit errors; }
