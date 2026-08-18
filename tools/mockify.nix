# Mockify: mirror a secrets tree with structurally identical mock content.
# Pure Nix, no nixpkgs dependency (nixpkgs is optional, needed only for
# secrets files that are functions needing lib/pkgs).
#
# Usage:
#   nix eval --impure --json -f ./mockify.nix --argstr src /abs/path/to/secrets
#   nix eval --impure --json -f ./mockify.nix \
#     --argstr src /abs/path/to/secrets \
#     --argstr nixpkgs /nix/store/...-nixpkgs
#
# Output: { tree = { relpath: content | "__MOCK_AGE__" },
#           files = [ { finalRel, oldRel, verbatim } ],
#           dropped = [ oldRel ] }
#
# Rules (applied recursively, same types with same types):
#   string  -> "mock"      int   -> 0        float -> 0.0
#   bool    -> false       null  -> null     path  -> "/tmp"
#   attrset -> same keys, mocked values      list  -> same length, mocked elements
#   .nix    -> import, mock leaves, re-serialize
#   .age    -> sentinel "__MOCK_AGE__"; the shell wrapper copies ./mock.age
#              (an agenix-encrypted "mock" blob) there verbatim
#   other   -> "mock\n" placeholder
#
# Per-folder overrides via `.noleaks.nix` (see PLAN.noleaks.md):
#   filename   { alphabetize, compact } — how this folder's FILES are treated
#   foldername { alphabetize, compact } — how this folder's SUBFOLDERS are treated
#   folder     { "<rel>" = { filename, foldername, recurse } } — subfolder settings
#   replace    { "<from>" = "<to>" } — literal string replacements
# Top-level filename/foldername ≡ folder.".". Settings cascade; the nearest
# (deepest) definition wins per key. `.noleaks.nix` is never emitted.
#
#   alphabetize: rename entries to consecutive keys a, b, c, ... aa, ab ...
#                (bijective base-26), files keep their extension.
#   compact:     files merge into one file per extension "a.<ext>" (winner =
#                the file with a replace block, else first by name; >1 replace
#                blocks is a hard error; all files in the group must share the
#                same schema, list lengths ignored). Extensionless files are
#                NOT merged — they become a, b, ... ALPHABET[n]. Folders merge
#                into a single "a" (winner = subfolder containing a replace
#                block, else first by name).
#   replace:     inline `# leaks.nix replace start/with/end` blocks (.nix
#                files only) and config pairs are literal string substitution.
#                A file with applicable replacements ships its real text with
#                substitutions (verbatim, not further mocked). Inline markers
#                always win over config replace for .nix files, which wins over
#                the automatic rename pairs produced by alphabetize/compact
#                (applied only to .nix sources, so imports of renamed files keep
#                working).

{ src, nixpkgs ? null, system ? builtins.currentSystem }:

let
  inherit (builtins)
    readDir attrNames isAttrs isList isString isInt isFloat isBool isPath isFunction
    length concatStringsSep concatMap map filter mapAttrs substring abort functionArgs
    listToAttrs elemAt split replaceStrings toJSON sort foldl' genList elem head hasAttr
    stringLength any toString lessThan all;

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

  # -- string escaping -------------------------------------------------------

  escapeStr = s: builtins.replaceStrings
    [ "\\" "\"" "\n" "\t" "\r" ]
    [ "\\\\" "\\\"" "\\n" "\\t" "\\r" ] s;

  # -- nix value -> nix source ----------------------------------------------

  concatMapStringsSep = sep: f: xs: concatStringsSep sep (map f xs);

  attrName = n:
    if builtins.match "^[a-zA-Z_][a-zA-Z0-9_-]*$" n != null then n
    else "\"" + escapeStr n + "\"";

  serialize = v:
    if v == null then "null"
    else if isBool v then (if v then "true" else "false")
    else if isInt v then toString v
    else if isFloat v then toString v
    else if isString v then "\"" + escapeStr v + "\""
    else if isList v then "[ " + concatMapStringsSep " " serialize v + " ]"
    else if isAttrs v then
      "{ " + concatStringsSep " " (map (n: attrName n + " = " + serialize v.${n} + ";") (attrNames v)) + " }"
    else abort "mockify: cannot serialize value (type: ${builtins.typeOf v})";

  # -- path helpers ----------------------------------------------------------

  srcPath = if isString src then builtins.toPath src else src;

  pathOf = rel: builtins.toPath (if rel == "" then toString srcPath else "${toString srcPath}/${rel}");

  joinRel = a: b: if a == "" then b else a + "/" + b;

  depth = rel:
    let noSlash = replaceStrings [ "/" ] [ "" ] rel;
    in stringLength rel - stringLength noSlash;

  startsWith = prefix: s:
    builtins.substring 0 (stringLength prefix) s == prefix;

  isUnder = rel: t:
    if t == "" then true
    else rel == t || startsWith (t + "/") rel;

  lastIndex = ch: s: let n = stringLength s; in
    let go = i: if i < 0 then -1
                else if substring i 1 s == ch then i
                else go (i - 1);
    in go (n - 1);

  basename = rel:
    let si = lastIndex "/" rel;
    in if si < 0 then rel else substring (si + 1) (stringLength rel - si - 1) rel;

  dirnameOf = rel:
    let si = lastIndex "/" rel;
    in if si < 0 then "" else substring 0 si rel;

  # base + extension (extension includes the leading dot, "" if none)
  splitName = name:
    let di = lastIndex "." name;
    in if di < 0 then { base = name; ext = ""; }
       else { base = substring 0 di name; ext = substring di (stringLength name - di) name; };

  isExt = ext: name: (splitName name).ext == ext;

  # n-th consecutive key (bijective base-26 / Excel columns): 1->a, 26->z, 27->aa
  alphabet = n:
    let
      mod = a: b: a - (a / b) * b;
      go = m:
        let n' = m - 1;
            d = mod n' 26;
            rest = n' / 26;
            c = substring d 1 "abcdefghijklmnopqrstuvwxyz";
        in if rest == 0 then c else go rest + c;
    in go n;

  contains = pat: s: pat != "" && (replaceStrings [ pat ] [ "" ] s != s);

  # -- .noleaks.nix config cascade -------------------------------------------

  defaultToggle = { alphabetize = false; compact = false; };
  defaultCfg = { filename = defaultToggle; foldername = defaultToggle; };

  # all directories (rel paths, root = "") in the tree
  dirsOf = rel:
    let entries = readDir (pathOf rel);
        subs = sort lessThan (filter (n: entries.${n} == "directory") (attrNames entries));
    in [ rel ] ++ concatMap (d: dirsOf (joinRel rel d)) subs;

  allDirs = dirsOf "";

  markerOf = rel:
    let entries = readDir (pathOf rel); in
    if hasAttr ".noleaks.nix" entries then
      import (pathOf (joinRel rel ".noleaks.nix"))
    else null;

  markers = filter (m: m.cfg != null)
    (map (rel: { dir = rel; cfg = markerOf rel; }) allDirs);

  stripDots = p: if startsWith "./" p then substring 2 (stringLength p - 2) p else p;

  # naming entries: { target, cfg = { filename, foldername }, recurse, mdepth }
  namingEntries = concatMap (m:
    let
      self = {
        target = m.dir;
        cfg = {
          filename = m.cfg.filename or defaultToggle;
          foldername = m.cfg.foldername or defaultToggle;
        };
        recurse = false;
        mdepth = depth m.dir;
      };
      folderEntries = concatMap (p:
        let s = m.cfg.folder.${p};
            t = if p == "." then m.dir else joinRel m.dir (stripDots p);
        in [ {
          target = t;
          cfg = {
            filename = s.filename or defaultToggle;
            foldername = s.foldername or defaultToggle;
          };
          recurse = s.recurse or false;
          mdepth = depth m.dir;
        } ]) (attrNames (m.cfg.folder or {}));
    in [ self ] ++ folderEntries) markers;

  # effective naming config for a directory: merge of every entry that applies
  # to it, outermost (shallowest) first, deepest wins per key.
  effectiveCfg = rel:
    let
      applicable = filter (e:
        e.target == rel || (e.recurse && isUnder rel e.target)) namingEntries;
      ordered = sort (a: b:
        a.mdepth < b.mdepth ||
        (a.mdepth == b.mdepth && depth a.target < depth b.target)) applicable;
      merge = acc: e: {
        filename = acc.filename // e.cfg.filename;
        foldername = acc.foldername // e.cfg.foldername;
      };
    in foldl' merge defaultCfg ordered;

  # effective replace map: merge of every marker at-or-above the directory
  # (a marker's replace applies to every file below it), deepest wins per key.
  effectiveReplace = rel:
    let
      ancestors = filter (m: isUnder rel m.dir) markers;
      ordered = sort (a: b: depth a.dir < depth b.dir) ancestors;
    in foldl' (acc: m: acc // (m.cfg.replace or { })) { } ordered;

  # -- inline replace blocks --------------------------------------------------

  isMarkerLine = kind: line:
    builtins.match "^[[:space:]]*#[[:space:]]*leaks\\.nix[[:space:]]+replace[[:space:]]+${kind}[[:space:]]*$" line != null;

  anyLineMatch = re: text: any (l: isString l && builtins.match re l != null) (split "\n" text);

  hasInlineMarkers = text:
    anyLineMatch ".*#[[:space:]]*leaks\\.nix[[:space:]]+replace[[:space:]]+start.*" text;

  # to-lines are `#`-commented mock content; drop the comment prefix when
  # collecting the replacement text (from-lines are real and never stripped)
  stripCommentPrefix = line:
    let m = builtins.match "^[[:space:]]*#[[:space:]]?(.*)$" line; in
    if m == null then line else builtins.head m;

  # Scan for `# leaks.nix replace start/with/end` blocks.
  #
  # Between start/with: from-lines are real uncommented Nix (the secret).
  # Between with/end:   to-lines are `#`-commented mock content.
  #
  # Returns:
  #   original – the file with only the three marker lines removed; from-lines
  #              stay in place, to-lines are dropped.  Used for schema import.
  #   replaced – the file with marker lines removed AND from-lines swapped for
  #              to-lines (the mock).  This is the final mock content for the
  #              block regions; only surrounding (non-block) text still needs
  #              auto/config replaces applied by the caller.
  #   hasBlock – true when at least one block was found (used for the verbatim flag).
  parseInline = text:
    let
      lines = split "\n" text;
      init = { phase = "none"; toLines = [ ];
               hasBlock = false; original = [ ]; replaced = [ ]; };
      step = acc: line:
        if !(isString line) then acc
        else if isMarkerLine "start" line then acc // { phase = "from"; toLines = [ ]; }
        else if isMarkerLine "with" line then acc // { phase = "to"; toLines = [ ]; }
        else if isMarkerLine "end" line then
          acc // {
            phase = "none";
            hasBlock = true;
            replaced = acc.replaced ++ [ (concatStringsSep "\n" acc.toLines) ];
          }
        else if acc.phase == "from" then acc // {
          original = acc.original ++ [ line ];
        }
        else if acc.phase == "to" then acc // { toLines = acc.toLines ++ [ (stripCommentPrefix line) ]; }
        else acc // { original = acc.original ++ [ line ]; replaced = acc.replaced ++ [ line ]; };
      res = foldl' step init lines;
    in {
      inherit (res) hasBlock;
      original = concatStringsSep "\n" res.original;
      replaced = concatStringsSep "\n" res.replaced;
    };

  # apply a from->to attrset (longest from first); "" keys are skipped
  applyPairs = text: merged:
    let
      ordered = sort (a: b: stringLength a > stringLength b)
        (filter (k: k != "") (attrNames merged));
    in if ordered == [ ] then text
       else replaceStrings ordered (map (k: merged.${k}) ordered) text;

  # -- inline marker invariant: the target lines are comments -----------------
  # A block's target (to) lines must be `#` comments; the from lines + the
  # surrounding code then read as valid Nix before mockify strips the block.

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

  # -- schema (for compact same-schema check) --------------------------------
  # attrset keys + leaf types must match; list lengths do NOT matter.

  schemaOf = v:
    if isAttrs v then { kind = "attrs"; keys = map (n: [ n (schemaOf v.${n}) ]) (attrNames v); }
    else if isList v then { kind = "list"; }
    else if isFunction v then { kind = "function"; args = map (n: { name = n; defaulted = (functionArgs v).${n}; }) (attrNames (functionArgs v)); }
    else if isString v then { kind = "string"; }
    else if isPath v then { kind = "string"; }
    else if isInt v then { kind = "int"; }
    else if isFloat v then { kind = "float"; }
    else if isBool v then { kind = "bool"; }
    else if v == null then { kind = "null"; }
    else { kind = "unknown"; };

  # -- config guessing --------------------------------------------------------

  secretNamesIn = text:
    let
      unquoted = builtins.split "config\\.age\\.secrets\\.([a-zA-Z0-9_-]+)\\.path" text;
      quoted = builtins.split "config\\.age\\.secrets\\.\"([^\"]+)\"\\.path" text;
    in concatMap (p: if isList p then [ (builtins.elemAt p 0) ] else []) (unquoted ++ quoted);

  isPosConfig = text:
    let
      lines = split "\n" text;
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
           else abort "mockify: secrets function requires 'lib'; pass nixpkgs=... (or set LEAKS_NIXPKGS)")
        else if n == "pkgs" then
          (if hasNixpkgs then pkgsSet
           else abort "mockify: secrets function requires 'pkgs'; pass nixpkgs=... (or set LEAKS_NIXPKGS)")
        else if n == "config" then mockConfig
        else abort "mockify: secrets function requires unknown argument '${n}' (guessed by name: lib -> nixpkgs.lib, pkgs -> nixpkgs packages, config -> { age.secrets.<name>.path = /tmp; }; arguments with defaults are skipped)";
    in f (listToAttrs (map (n: { name = n; value = guess n; }) required));

  # -- leaf mocking -----------------------------------------------------------

  mock = v:
    if isString v then "mock"
    else if isInt v then 0
    else if isFloat v then 0.0
    else if isBool v then false
    else if v == null then null
    else if isPath v then "/tmp"
    else if isList v then map mock v
    else if isAttrs v then mapAttrs (_: mock) v
    else if isFunction v then mock (applyFn false v)
    else abort "mockify: secrets must be pure data (cannot mock type ${builtins.typeOf v})";

  serializeFn = posConfig: f:
    let
      args = functionArgs f;
      argList = map (n: if args.${n} then attrName n + " ? null" else attrName n) (attrNames args);
      head' =
        if posConfig then "config"
        else if argList == [ ] then "{ ... }"
        else "{ " + concatStringsSep ", " argList + ", ... }";
    in head' + ": " + serialize (mock (applyFn posConfig f));

  # -- file content -----------------------------------------------------------

  mockNix = p: text:
    let v = import p;
    in if isFunction v then serializeFn (isPosConfig text) v else serialize (mock v);

  # -- tree walk --------------------------------------------------------------
  # Pass 1: apply filename/foldername settings, producing the final file set and
  # the rename map. A walk of a directory returns:
  #   { files = [ { finalRel, oldRel, path } ], dirRenames = [ { from, to } ] }

  # all files (pre-rename), relative to src root
  treeFiles = rel: outRel:
    let entries = readDir (pathOf rel);
        names = sort lessThan (filter (n: n != ".git" && n != ".noleaks.nix") (attrNames entries));
    in concatMap (n:
      if entries.${n} == "directory" then treeFiles (joinRel rel n) (joinRel outRel n)
      else [ { rel = joinRel outRel n; path = pathOf (joinRel rel n); } ]) names;

  allFiles = treeFiles "" "";

  inlineRels = map (f: f.rel) (filter (f: hasInlineMarkers (builtins.readFile f.path)) allFiles);

  subtreeHasInline = dirRel: any (rel: isUnder rel dirRel) inlineRels;

  mergeWalk = a: b: {
    files = a.files ++ b.files;
    dirRenames = a.dirRenames ++ b.dirRenames;
    dropped = a.dropped ++ b.dropped;
  };
  emptyWalk = { files = [ ]; dirRenames = [ ]; dropped = [ ]; };
  walkList = xs: foldl' mergeWalk emptyWalk xs;

  fileRec = finalRel: oldRel: { inherit finalRel oldRel; path = pathOf oldRel; };

  # Nix source usable for schema imports: inline marker blocks are stripped
  # first, since a file carrying them is not necessarily valid Nix on its own.
  schemaSourceOf = p:
    let text = builtins.readFile p;
    in if hasInlineMarkers text then (parseInline text).original else text;

  mergeFileGroup = realRel: outRel: group:
    let
      winners = filter (f: elem (joinRel realRel f) inlineRels) group;
      nonAge = filter (f: (splitName f).ext != ".age") group;
      schemas = map (f:
        let p = pathOf (joinRel realRel f);
            text = builtins.readFile p;
            v = import (builtins.toFile "schema.nix" (schemaSourceOf p));
        in schemaOf (if isFunction v then applyFn (isPosConfig text) v else v)) nonAge;
      sameSchema = nonAge == [ ] || (all (s: s == head schemas) schemas);
    in
      if length winners > 1 then
        abort "mockify: compact ${realRel}: ${toString (length winners)} files have a replace block (${toJSON winners}); at most one allowed per compact group"
      else if !sameSchema then
        abort "mockify: compact ${realRel}: files have differing schema (${toJSON schemas}); same schema (keys + leaf types) required within a compact group"
      else let
        winner = if winners != [ ] then head winners else head group;
        losers = filter (f: f != winner) group;
      in {
        files = [ (fileRec (joinRel outRel ("a" + (splitName winner).ext)) (joinRel realRel winner)) ];
        dropped = map (f: { oldRel = joinRel realRel f; }) losers;
      };

  compactFiles = realRel: outRel: files:
    let
      withExt = filter (f: (splitName f).ext != "") files;
      noExt = filter (f: (splitName f).ext == "") files;
      exts = unique (map (f: (splitName f).ext) withExt);
      merged = foldl' (acc: g: let m = mergeFileGroup realRel outRel g; in {
        files = acc.files ++ m.files;
        dropped = acc.dropped ++ m.dropped;
      }) { files = [ ]; dropped = [ ]; } (map (e: filter (f: (splitName f).ext == e) withExt) exts);
      noExtOut = map (i:
        let f = elemAt noExt i;
        in fileRec (joinRel outRel (alphabet (i + 1))) (joinRel realRel f))
        (genList (i: i) (length noExt));
    in { files = merged.files ++ noExtOut; dropped = merged.dropped; };

  processFiles = realRel: outRel: files: toggle:
    if toggle.compact then compactFiles realRel outRel files
    else if toggle.alphabetize then
      {
        files = map (i:
          let f = elemAt files i;
              sn = splitName f;
          in fileRec (joinRel outRel (alphabet (i + 1) + sn.ext)) (joinRel realRel f))
          (genList (i: i) (length files));
        dropped = [ ];
      }
    else
      {
        files = map (f: fileRec (joinRel outRel f) (joinRel realRel f)) files;
        dropped = [ ];
      };

  compactDirs = realRel: outRel: dirs:
    if dirs == [ ] then emptyWalk
    else let
      winners = filter (d: subtreeHasInline (joinRel realRel d)) dirs;
    in
      if length winners > 1 then
        abort "mockify: compact ${realRel}: ${toString (length winners)} subfolders contain a replace block (${toJSON winners}); at most one allowed per compact group"
      else let
        winner = if winners != [ ] then head winners else head dirs;
        losers = filter (d: d != winner) dirs;
        dropped = concatMap (d:
          map (f: { oldRel = f.rel; }) (treeFiles (joinRel realRel d) (joinRel realRel d))) losers;
      in mergeWalk (walk (joinRel realRel winner) (joinRel outRel "a"))
        { files = [ ]; dirRenames = [ ]; inherit dropped; };

  walk = realRel: outRel:
    let
      cfg = effectiveCfg realRel;
      entries = readDir (pathOf realRel);
      names = sort lessThan (filter (n: n != ".git" && n != ".noleaks.nix") (attrNames entries));
      files = filter (n: entries.${n} == "regular") names;
      dirs = filter (n: entries.${n} == "directory") names;
      fileOut = processFiles realRel outRel files cfg.filename;
      dirOut =
        if cfg.foldername.compact then compactDirs realRel outRel dirs
        else if cfg.foldername.alphabetize then
          walkList (map (i:
            let d = elemAt dirs i;
            in walk (joinRel realRel d) (joinRel outRel (alphabet (i + 1))))
            (genList (i: i) (length dirs)))
        else
          walkList (map (d: walk (joinRel realRel d) (joinRel outRel d)) dirs);
      dirRename =
        if realRel == "" then [ ]
        else if basename outRel != basename realRel
             then [ { from = basename realRel; to = basename outRel; } ]
             else [ ];
    in {
      files = fileOut.files ++ dirOut.files;
      dropped = fileOut.dropped ++ dirOut.dropped;
      dirRenames = dirRename ++ dirOut.dirRenames;
    };

  walkResult = walk "" "";

  results = walkResult.files;
  droppedRels = map (d: d.oldRel) walkResult.dropped;

  renamePairs =
    walkResult.dirRenames ++
    map (r: { from = basename r.oldRel; to = basename r.finalRel; })
      (filter (r: r.finalRel != r.oldRel) results);

  autoPairs = listToAttrs (map (p: { name = p.from; value = p.to; }) renamePairs);

  # -- pass 2: content --------------------------------------------------------

  isVerbatim = r:
    let
      text = builtins.readFile r.path;
      cfgR = effectiveReplace (dirnameOf r.oldRel);
    in
      hasInlineMarkers text ||
      any (k: contains k text) (attrNames cfgR);

  nixFiles = filter (r: isExt ".nix" (basename r.oldRel)) results;
  structuralNix = filter (r: !(isVerbatim r)) nixFiles;

  secretNames = unique (concatMap
    (r: secretNamesIn (builtins.readFile r.path)) structuralNix);

  mockConfig = {
    age.secrets = listToAttrs (map (n: { name = n; value = { path = /tmp; }; }) secretNames);
  };

  contentOf = r:
    let
      name = basename r.oldRel;
      text = builtins.readFile r.path;
      dir = dirnameOf r.oldRel;
      cfgR = effectiveReplace dir;
      isNix = isExt ".nix" name;
      inline = parseInline text;
      autoMap = if isNix then autoPairs else { };
      merged = autoMap // cfgR;
      hasConfigMatch = any (k: contains k text) (attrNames cfgR);
      verbatim = (isNix && inline.hasBlock) || hasConfigMatch;
    in
      if isExt ".age" name then "__MOCK_AGE__"
      else if verbatim then applyPairs (if isNix && inline.hasBlock then inline.replaced else text) merged
      else if isNix then mockNix r.path text
      else applyPairs "mock\n" cfgR;   # placeholder also gets config replaces

  badMarkers = filter (f: (markerViolation (builtins.readFile f.path)) != null)
    (filter (f: isExt ".nix" (basename f.rel))
      (filter (f: hasInlineMarkers (builtins.readFile f.path)) allFiles));

in
if badMarkers != [ ] then
  abort "mockify: inline replace block must be valid Nix before processing: ${toJSON (map (f: { file = f.rel; error = markerViolation (builtins.readFile f.path); }) badMarkers)}"
else {
  tree = listToAttrs (map (r: { name = r.finalRel; value = contentOf r; }) results);
  files = map (r: { finalRel = r.finalRel; oldRel = r.oldRel; verbatim = isVerbatim r; }) results;
  dropped = droppedRels;
}
