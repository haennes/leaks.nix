# Verify: assert the mock tree mirrors the real tree, given mockify's mapping.
#
# mockify.nix now renames/merges paths (alphabetize/compact) and ships some
# files verbatim (inline replace blocks / config replace matches). This tool
# therefore does NOT compare path sets directly — it checks that:
#   - the source files the walk produced (mapping.oldRel) are exactly the real
#     tree, and the mock tree is exactly the walk output (mapping.finalRel)
#   - every non-verbatim .nix pair has identical structural shape
#     (attrset keys, list lengths, leaf types) and, for functions, the same
#     signature (named args + default-presence)
#
# Verbatim .nix files are intentionally real text (user-provided replace), so
# nothing is verified structurally — there is no mock shape to compare.
#
# Usage:
#   nix eval --impure --json -f ./verify.nix \
#     --argstr src /abs/path/to/real/secrets \
#     --argstr mock /abs/path/to/mock/secrets \
#     --argstr mapping /path/to/mockify-files.json
#     --argstr dropped /path/to/mockify-dropped.json
#   nix eval --impure --json -f ./verify.nix \
#     --argstr src ... --argstr mock ... --argstr mapping ... --argstr dropped ... \
#     --argstr nixpkgs /nix/store/...-nixpkgs
#
# Output: { ok = <bool>, errors = [ ... ] }

{ src, mock, mapping, dropped ? [ ], nixpkgs ? null, system ? builtins.currentSystem }:

let
  inherit (builtins)
    readDir attrNames isAttrs isList isString isInt isFloat isBool isPath isFunction length
    concatMap filter sort lessThan toJSON abort substring functionArgs listToAttrs map elem
    elemAt genList fromJSON split foldl' any concatStringsSep;

  hasNixpkgs = nixpkgs != null && nixpkgs != "";
  pkgsSet = if hasNixpkgs then import nixpkgs { inherit system; } else null;
  nixpkgsLib = if hasNixpkgs then pkgsSet.lib else null;

  # no builtins.unique on this Lix: dedup by tracking seen values
  unique = xs: let n = builtins.length xs; in
    builtins.concatMap (i:
      let x = builtins.elemAt xs i;
          seen = builtins.genList (j: builtins.elemAt xs j) i;
      in if builtins.elem x seen then [ ] else [ x ])
    (builtins.genList (i: i) n);

  # -- config guessing (mirrors mockify.nix) ---------------------------------
  # Same extraction and mock config as mockify, so both apply functions with
  # the identical guessed `config`.

  secretNamesIn = text:
    let
      unquoted = builtins.split "config\\.age\\.secrets\\.([a-zA-Z0-9_-]+)\\.path" text;
      quoted = builtins.split "config\\.age\\.secrets\\.\"([^\"]+)\"\\.path" text;
    in concatMap (p: if isList p then [ (builtins.elemAt p 0) ] else []) (unquoted ++ quoted);

  isPosConfig = text:
    let
      lines = builtins.split "\n" text;
      code = filter (l:
        builtins.isString l &&
        builtins.match "^[[:space:]]*$" l == null &&
        builtins.match "^[[:space:]]*#.*" l == null
      ) lines;
    in code != [ ] && builtins.match "^[[:space:]]*config:.*" (builtins.elemAt code 0) != null;

  applyFn = posConfig: f:
    if posConfig then f mockConfig
    else let
      args = functionArgs f;
      required = filter (n: !args.${n}) (attrNames args);
      guess = n:
        if n == "lib" then
          (if hasNixpkgs then nixpkgsLib
           else abort "verify: secrets function requires 'lib'; pass nixpkgs=... (or set LEAKS_NIXPKGS)")
        else if n == "pkgs" then
          (if hasNixpkgs then pkgsSet
           else abort "verify: secrets function requires 'pkgs'; pass nixpkgs=... (or set LEAKS_NIXPKGS)")
        else if n == "config" then mockConfig
        else abort "verify: secrets function requires unknown argument '${n}' (guessed by name: lib -> nixpkgs.lib, pkgs -> nixpkgs packages, config -> { age.secrets.<name>.path = /tmp; })";
    in f (listToAttrs (map (n: { name = n; value = guess n; }) required));

  apply = posConfig: v: if isFunction v then applyFn posConfig v else v;

  shapeOf = v:
    if isAttrs v then { kind = "attrs"; keys = map (n: [ n (shapeOf v.${n}) ]) (attrNames v); }
    else if isList v then { kind = "list"; len = length v; elems = map shapeOf v; }
    else if isFunction v then
      { kind = "function"; args = map (n: { name = n; defaulted = (functionArgs v).${n}; }) (attrNames (functionArgs v)); }
    else if isString v then { kind = "string"; }
    else if isPath v then { kind = "string"; }
    else if isInt v then { kind = "int"; }
    else if isFloat v then { kind = "float"; }
    else if isBool v then { kind = "bool"; }
    else if v == null then { kind = "null"; }
    else { kind = "unknown"; };

  isExt = ext: name:
    let l = builtins.stringLength name; e = builtins.stringLength ext; in
    l >= e + 1 && substring (l - e) e name == ext;

  asPath = p: if builtins.isString p then builtins.toPath p else p;

  mappingVal = if isString mapping then fromJSON mapping else mapping;

  tree = dir: rel:
    let entries = readDir dir;
    in concatMap (name:
      if name == ".git" || name == ".noleaks.nix" then [ ]
      else let p = builtins.toPath "${toString dir}/${name}"; r = if rel == "" then name else rel + "/" + name; in
        if entries.${name} == "directory" then tree p r
        else [ r ]
    ) (attrNames entries);

  real = asPath src;
  mocks = asPath mock;

  realPaths = sort lessThan (tree real "");
  mockPaths = sort lessThan (tree mocks "");

  oldRels = sort lessThan (map (e: e.oldRel) mappingVal);
  finalRels = sort lessThan (map (e: e.finalRel) mappingVal);
  droppedVal = if isString dropped then fromJSON dropped else dropped;
  droppedRels = sort lessThan droppedVal;
  sortedCombined = sort lessThan (oldRels ++ droppedRels);

  checked = filter (e: isExt ".nix" e.oldRel && !e.verbatim) mappingVal;

  mockConfig = {
    age.secrets = listToAttrs (map (n: { name = n; value = { path = /tmp; }; })
      (unique (concatMap (p: secretNamesIn (builtins.readFile (builtins.toPath "${toString real}/${p}")))
        (map (e: e.oldRel) checked))));
  };

  checkShape = e:
    let
      r = import (builtins.toPath "${toString real}/${e.oldRel}");
      m = import (builtins.toPath "${toString mocks}/${e.finalRel}");
      rPos = isPosConfig (builtins.readFile (builtins.toPath "${toString real}/${e.oldRel}"));
      mPos = isPosConfig (builtins.readFile (builtins.toPath "${toString mocks}/${e.finalRel}"));
      sigErr =
        if !isFunction r && !isFunction m then [ ]
        else if shapeOf r == shapeOf m then [ ]
        else [ "signature mismatch: ${e.oldRel} -> ${e.finalRel}" ];
      shapeErr =
        if shapeOf (apply rPos r) == shapeOf (apply mPos m) then [ ]
        else [ "shape mismatch: ${e.oldRel} -> ${e.finalRel}" ];
    in sigErr ++ shapeErr;

  shapeErrors = concatMap checkShape checked;

  pathErrors =
    if sortedCombined == realPaths && mockPaths == finalRels then [ ]
    else [ "path mismatch: real=${toJSON realPaths} kept=${toJSON oldRels} dropped=${toJSON droppedRels} mock=${toJSON mockPaths} finalRels=${toJSON finalRels}" ];

  # -- inline marker invariant (mirrors mockify.nix) --------------------------
  # A block's target (to) lines must be `#` comments; the from lines + the
  # surrounding code then read as valid Nix before mockify strips the block.

  isMarkerLine = kind: line:
    builtins.match "^[[:space:]]*#[[:space:]]*leaks\\.nix[[:space:]]+replace[[:space:]]+${kind}[[:space:]]*$" line != null;

  hasInlineMarkers = text:
    any (l: isString l &&
      builtins.match "^[[:space:]]*#[[:space:]]*leaks\\.nix[[:space:]]+replace[[:space:]]+start[[:space:]]*$" l != null)
      (split "\n" text);

  # every target line across the file's blocks
  targetLinesOf = text:
    let
      lines = split "\n" text;
      go = acc: line:
        if !(isString line) then acc
        else if isMarkerLine "start" line then acc // { phase = "from"; }
        else if isMarkerLine "with" line then acc // { phase = "to"; }
        else if isMarkerLine "end" line then acc // { phase = "none"; }
        else if acc.phase == "to" then acc // { to = acc.to ++ [ line ]; }
        else acc;
    in (foldl' go { phase = "none"; to = [ ]; } lines).to;

  # file with only the marker lines removed; from + target lines stay, so this
  # is the content "before" the replacement is applied.
  beforeContentOf = text:
    concatStringsSep "\n" (filter (l:
      isString l && !(isMarkerLine "start" l) && !(isMarkerLine "with" l) && !(isMarkerLine "end" l))
      (split "\n" text));

  validNix = text:
    (builtins.tryEval (import (builtins.toFile "inline-before.nix" text))).success;

  # null if the file obeys the invariant, else the violation reason
  markerViolation = text:
    let
      badTargets = filter (l: l != "" && builtins.match "^[[:space:]]*#.*" l == null)
        (targetLinesOf text);
    in
      if badTargets != [ ] then "target lines are not # comments (${toJSON badTargets})"
      else if !(validNix (beforeContentOf text)) then "content before the replace block is not valid Nix"
      else null;

  markerErrors = concatMap (e:
    let
      path = builtins.toPath "${toString real}/${e.oldRel}";
      viol = if hasInlineMarkers (builtins.readFile path) then markerViolation (builtins.readFile path) else null;
    in if viol == null then [ ] else [ "marker invariant: ${e.oldRel}: ${viol}" ])
    (filter (e: isExt ".nix" e.oldRel) mappingVal);

  errors = pathErrors ++ shapeErrors ++ markerErrors;

in { ok = errors == [ ]; inherit errors; }
