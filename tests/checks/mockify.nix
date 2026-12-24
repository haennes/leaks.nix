# core: pure mockify + verify
#
# (agenix decrypt of the mock .age is validated in the VM test
#  "agenix-decrypt"; sandboxed builders cannot run `nix` inside
#  agenix, and nested nix is forbidden by design.)
{ pkgs, lib, verifyResult, mockTree, tools, ... }:

pkgs.runCommand "check-mockify" { } ''
  set -euxo pipefail
  exec > >(tee "$TMPDIR/trace.log") 2>&1

  ${lib.optionalString (!verifyResult.ok) ''
    echo "verify failed: ${builtins.toJSON verifyResult.errors}" >&2
    exit 1
  ''}

  grep -q 'password = "mock"' ${mockTree}/wifi.nix
  grep -q 'retries = 0' ${mockTree}/wifi.nix
  grep -q 'ratio = 0.0' ${mockTree}/wifi.nix
  grep -q 'flag = false' ${mockTree}/wifi.nix
  grep -q 'nada = null' ${mockTree}/wifi.nix
  grep -q '\[ "mock" "mock" \]' ${mockTree}/subdir/list.nix

  # function secret: still a function with the same signature,
  # body = mocked result of applying it with guessed lib/pkgs args
  grep -q '{ lib, pkgs, ... }:' ${mockTree}/tokens.nix
  grep -q 'binary = "mock"' ${mockTree}/tokens.nix
  grep -q 'token = "mock"' ${mockTree}/tokens.nix
  grep -q 'count = 0' ${mockTree}/tokens.nix
  grep -q 'ratio = 0.0' ${mockTree}/tokens.nix
  grep -q 'flag = false' ${mockTree}/tokens.nix
  grep -q 'nada = null' ${mockTree}/tokens.nix
  grep -q '\[ "mock" "mock" \]' ${mockTree}/tokens.nix
  ! grep -q 'hunter2' ${mockTree}/tokens.nix
  ! grep -q 'hello' ${mockTree}/tokens.nix

  # config-guessing: `{ config, ... }` functions read secret paths
  # from a mock config built from `config.age.secrets.<name>.path`
  grep -q '{ config, ... }:' ${mockTree}/machine.nix
  grep -q 'keyPath = "./mocked"' ${mockTree}/machine.nix
  grep -q 'dbPath = "./mocked"' ${mockTree}/machine.nix
  grep -q 'machine = "mock"' ${mockTree}/machine.nix
  # positional `config: ...` functions are applied + re-emitted
  grep -q 'config: "./mocked"' ${mockTree}/posconfig.nix

  # every .age mock is the committed agenix blob
  cmp ${mockTree}/service.age ${tools}/mock.age

  echo "check-mockify: ok"
  touch $out
''
