# nixpkgs injection
#
# The push-hook (publish-public.nu) resolves the config repo's flake `nixpkgs`
# input via getFlake when LEAKS_NIXPKGS is unset. getFlake on an arbitrary path
# is impure, so this check runs the same test purely: the fixture-config
# lockfile pins the exact nixpkgs the hook would resolve, and we assert it
# matches the input the test mocks with — then run the full injection
# assertions.
{ pkgs, lib, nixpkgs, system, fixtureConfig, ... }:

let
  fixtureLock = builtins.fromJSON (builtins.readFile "${fixtureConfig}/flake.lock");
  locked = fixtureLock.nodes.nixpkgs.locked;
  injected = import ../inject-nixpkgs.nix { inherit nixpkgs system; };
in pkgs.runCommand "check-inject-nixpkgs" { } ''
  set -euxo pipefail

  # the hook's getFlake resolution must land on the same nixpkgs
  # that the pure test mocks with (rev + narHash identity)
  test "${locked.rev}" = "${nixpkgs.rev}"
  test "${locked.narHash}" = "${nixpkgs.narHash}"

  ${lib.optionalString (!injected.ok) ''
    printf '%s\n' ${lib.escapeShellArg "inject-nixpkgs verify failed: ${builtins.toJSON injected.tokens}"} >&2
    exit 1
  ''}

  echo "check-inject-nixpkgs: ok (injected ${injected.injected})"
  touch $out
''
