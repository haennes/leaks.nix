# tests/inject-nixpkgs.nix
#
# Test the push-hook's nixpkgs injection path:
#   1. resolve the config repo's flake input `nixpkgs` — exactly what
#      publish-public.nu does when LEAKS_NIXPKGS is unset (the git-hook
#      environment) — and inject it as mockify's nixpkgs
#   2. mock the fixture secrets with it and assert that function files stay
#      functions with the same signature and that no real bytes leak
#
# usage (impure, real getFlake resolution):
#   nix eval --impure --json --expr 'import ./tests/inject-nixpkgs.nix { }'
#
# usage (pure, as a flake check — pass the locked input explicitly):
#   import ./tests/inject-nixpkgs.nix { nixpkgs = <flake input>; }

{ nixpkgs ? null, system ? null }:
let
  injected =
    if nixpkgs != null then builtins.toString nixpkgs
    else builtins.toString (builtins.getFlake "path:${toString ./fixture-config}").inputs.nixpkgs;

  mockify = args: import ../tools/mockify.nix ({
    nixpkgs = injected;
    system = if system != null then system else builtins.currentSystem;
  } // args);

  out = (mockify { src = ./fixture; }).tree;
  tokens = out."tokens.nix";
  wifi = out."wifi.nix";
  machine = out."machine.nix";
  posconfig = out."posconfig.nix";

  contains = needle: hay: builtins.replaceStrings [ needle ] [ "" ] hay != hay;
in
{
  injected = injected;
  ok =
    # the injected nixpkgs is a real nixpkgs source, and the resolution worked
    builtins.pathExists (injected + "/lib/default.nix") &&
    # function file stays a function with the same signature
    contains "{ lib, pkgs, ... }:" tokens &&
    # body is mocked
    contains "binary = \"mock\"" tokens &&
    contains "token = \"mock\"" tokens &&
    contains "count = 0" tokens &&
    # no real bytes leak
    !(contains "hunter2" tokens) &&
    !(contains "hello" tokens) &&
    # pure-data files still mock
    contains "password = \"mock\"" wifi &&
    !(contains "hunter2" wifi) &&
    # config-guessing: `{ config, ... }` and positional `config:` functions
    # read secret paths from the mock config extracted from the files
    contains "{ config, ... }:" machine &&
    contains "keyPath = \"./mocked\"" machine &&
    contains "dbPath = \"./mocked\"" machine &&
    contains "config: \"./mocked\"" posconfig;
  tokens = tokens;
}
