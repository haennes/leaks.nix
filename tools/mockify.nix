# Mockify: mirror a secrets tree with structurally identical mock content.
# Pure Nix, no nixpkgs dependency (nixpkgs is optional, needed only for
# secrets files that are functions).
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
#   args with defaults are skipped when applying (their default applies)
#   any other required arg -> loud abort (documented limitation)
# Requires `nixpkgs` (a nixpkgs checkout path); without it, functions abort.

{ src, nixpkgs ? null, system ? builtins.currentSystem }:

let
  inherit (builtins)
    readDir attrNames isAttrs isList isString isInt isFloat isBool isPath isFunction
    length concatStringsSep concatMap map filter mapAttrs substring abort functionArgs
    listToAttrs;

  hasNixpkgs = nixpkgs != null && nixpkgs != "";
  pkgsSet = if hasNixpkgs then import nixpkgs { inherit system; } else null;
  nixpkgsLib = if hasNixpkgs then pkgsSet.lib else null;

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

  # -- functions: re-emit as a function with the same named args --------------
  # A function file is mocked AS a function (shape preserved): same named args
  # (defaulted args keep their default-presence via `? null`), always `...`,
  # and the body is the mocked result of applying it with the guessed inputs.

  serializeFn = f:
    if !hasNixpkgs then
      abort "mockify: secrets file is a function; pass nixpkgs=... (or set LEAKS_NIXPKGS) so it can be applied with guessed inputs (lib, pkgs)"
    else let
      args = functionArgs f;
      argList = map (n: if args.${n} then attrName n + " ? null" else attrName n) (attrNames args);
      head = if argList == [ ] then "{ ... }" else "{ " + concatStringsSep ", " argList + ", ... }";
    in head + ": " + serialize (mock (applyFn f));

  # -- apply a function with guessed named inputs -----------------------------

  applyFn = f:
    let args = functionArgs f;
        required = filter (n: !args.${n}) (attrNames args);
        guess = n:
          if n == "lib" then nixpkgsLib
          else if n == "pkgs" then pkgsSet
          else abort "mockify: secrets function requires unknown argument '${n}' (guessed by name: lib -> nixpkgs.lib, pkgs -> nixpkgs packages; arguments with defaults are skipped)";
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
    else if isFunction v then
      (if hasNixpkgs then mock (applyFn v)
       else abort "mockify: secrets file is a function; pass nixpkgs=... (or set LEAKS_NIXPKGS) so it can be applied with guessed inputs (lib, pkgs)")
    else abort "mockify: secrets must be pure data (cannot mock type ${builtins.typeOf v})";

  # -- file handling ---------------------------------------------------------

  isExt = ext: name:
    let l = builtins.stringLength name; e = builtins.stringLength ext; in
    l >= e + 1 && substring (l - e) e name == ext;

  srcPath = if isString src then builtins.toPath src else src;

  mockNix = p:
    let v = import p;
    in if isFunction v then serializeFn v else serialize (mock v);

  mockFile = name: p:
    if isExt ".nix" name then mockNix p
    else if isExt ".age" name then "__MOCK_AGE__"
    else "mock\n";

  # -- walk the tree ---------------------------------------------------------

  files = dir: rel:
    let entries = readDir dir;
    in concatMap (name:
      if name == ".git" then [ ]
      else let
        p = builtins.toPath "${toString dir}/${name}";
        r = if rel == "" then name else rel + "/" + name;
      in
        if entries.${name} == "directory" then files p r
        else [ { inherit r; content = mockFile name p; } ]
    ) (attrNames entries);

in
  builtins.listToAttrs (map (f: { name = f.r; value = f.content; }) (files srcPath ""))
