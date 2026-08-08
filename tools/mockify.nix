# Mockify: mirror a secrets tree with structurally identical mock content.
# Pure Nix, no nixpkgs dependency.
#
# Usage:
#   nix eval --impure --json -f ./mockify.nix --argstr src /abs/path/to/secrets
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

{ src }:

let
  inherit (builtins)
    readDir attrNames isAttrs isList isString isInt isFloat isBool isPath isFunction
    length concatStringsSep concatMap mapAttrs substring abort;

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
    else abort "mockify: secrets must be pure data (cannot mock type ${builtins.typeOf v})";

  # -- file handling ---------------------------------------------------------

  isExt = ext: name:
    let l = builtins.stringLength name; e = builtins.stringLength ext; in
    l >= e + 1 && substring (l - e) e name == ext;

  srcPath = if isString src then builtins.toPath src else src;

  mockNix = p: serialize (mock (import p));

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
