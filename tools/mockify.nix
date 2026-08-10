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
# Output: { "relpath": "file content" | "__MOCK_AGE__" for .age files, ... }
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
# Functions (attrset destructuring): re-emitted as a function so the shape is
# preserved (function -> function). The mock keeps the same named arguments
# (defaults preserve their presence via `? null`, the default VALUE is not
# recoverable) and always an ellipsis; its body is the result of applying the
# real function with guessed named inputs, then mocked. Guessing by name:
#   lib    -> nixpkgs.lib
#   pkgs   -> nixpkgs packages (import nixpkgs { inherit system; })
#   config -> mock config: every `config.age.secrets.<name>.path` mention in
#             the tree becomes `age.secrets.<name>.path = /tmp`
#   args with defaults are skipped when applying (their default applies)
#   any other required arg -> loud abort (documented limitation)
#
# Functions taking a single positional `config` argument (`config: ...`, no
# attrset destructuring) are detected from the file text and treated the same
# way: applied with the mock config and re-emitted as `config: ...`.
#
# Requires `nixpkgs` (a nixpkgs checkout path) only for functions that need
# lib or pkgs; config-only functions work without it.

{ src, nixpkgs ? null, system ? builtins.currentSystem }:

let
  inherit (builtins)
    readDir attrNames isAttrs isList isString isInt isFloat isBool isPath isFunction
    length concatStringsSep concatMap map filter mapAttrs substring abort functionArgs
    listToAttrs;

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

  # -- config guessing --------------------------------------------------------
  # Every `.nix` file is scanned for `config.age.secrets.<name>.path` mentions;
  # the mock config gives each referenced secret `path = /tmp`, so functions
  # that read secret paths can be applied.

  secretNamesIn = text:
    let
      unquoted = builtins.split "config\\.age\\.secrets\\.([a-zA-Z0-9_-]+)\\.path" text;
      quoted = builtins.split "config\\.age\\.secrets\\.\"([^\"]+)\"\\.path" text;
    in concatMap (p: if isList p then [ (builtins.elemAt p 0) ] else []) (unquoted ++ quoted);

  # a function file of the form `config: ...` (positional config arg)
  isPosConfig = text:
    let
      lines = builtins.split "\n" text;
      code = filter (l:
        builtins.isString l &&
        builtins.match "^[[:space:]]*$" l == null &&
        builtins.match "^[[:space:]]*#.*" l == null
      ) lines;
    in code != [ ] && builtins.match "^[[:space:]]*config:.*" (builtins.elemAt code 0) != null;

  # -- file tree -------------------------------------------------------------
  # First pass collects { rel, path } so config mentions can be read from every
  # file before any file is mocked.

  isExt = ext: name:
    let l = builtins.stringLength name; e = builtins.stringLength ext; in
    l >= e + 1 && substring (l - e) e name == ext;

  tree = dir: rel:
    let entries = readDir dir;
    in concatMap (name:
      if name == ".git" then [ ]
      else let
        p = builtins.toPath "${toString dir}/${name}";
        r = if rel == "" then name else rel + "/" + name;
      in
        if entries.${name} == "directory" then tree p r
        else [ { rel = r; path = p; } ]
    ) (attrNames entries);

  srcPath = if isString src then builtins.toPath src else src;
  fileList = tree srcPath "";

  secretNames = unique (concatMap
    (f: secretNamesIn (builtins.readFile f.path))
    (filter (f: isExt ".nix" f.rel) fileList));

  mockConfig = {
    age.secrets = listToAttrs (map (n: { name = n; value = { path = /tmp; }; }) secretNames);
  };

  # -- apply a function with guessed named inputs -----------------------------
  # posConfig = true -> the function is `config: ...` (single positional arg).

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

  # -- leaf mocking: same type, safe value -----------------------------------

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

  # -- functions: re-emit as a function with the same named args --------------
  # A function file is mocked AS a function (shape preserved): same named args
  # (defaulted args keep their default-presence via `? null`), always `...`,
  # and the body is the mocked result of applying it with the guessed inputs.
  # `config: ...` files are re-emitted as `config: ...`.

  serializeFn = posConfig: f:
    let
      args = functionArgs f;
      argList = map (n: if args.${n} then attrName n + " ? null" else attrName n) (attrNames args);
      head =
        if posConfig then "config"
        else if argList == [ ] then "{ ... }"
        else "{ " + concatStringsSep ", " argList + ", ... }";
    in head + ": " + serialize (mock (applyFn posConfig f));

  # -- file handling ---------------------------------------------------------

  mockNix = p:
    let v = import p;
        text = builtins.readFile p;
    in if isFunction v then serializeFn (isPosConfig text) v else serialize (mock v);

  mockFile = name: p:
    if isExt ".nix" name then mockNix p
    else if isExt ".age" name then "__MOCK_AGE__"
    else "mock\n";

in
  builtins.listToAttrs (map (f: { name = f.rel; value = mockFile f.rel f.path; }) fileList)
