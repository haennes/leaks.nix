# publish: git assembly + push, no nix eval
{ pkgs, system, tools, fixture, mockTree, ... }:

pkgs.runCommand "check-publish"
  { nativeBuildInputs = [ pkgs.git pkgs.nushell ]; }
  ''
    set -euo pipefail
    work="$PWD"

    # private secrets repo (git) from the fixture
    mkdir secrets-repo
    cp -r ${fixture}/. secrets-repo/
    git -C secrets-repo init -q
    git -C secrets-repo add -A
    git -C secrets-repo -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm init

    # private config repo with the secrets submodule
    mkdir config
    cat > config/flake.nix <<'FIXEOF'
    { outputs = { self, nixpkgs }:
        let
          system = builtins.currentSystem;
          lib = nixpkgs.lib;
          pkgs = nixpkgs.legacyPackages.${system};
          wifi = import ./secrets/wifi.nix;
          tokens = (import ./secrets/tokens.nix) { inherit lib pkgs; };
        in { lib = { mockPassword = wifi.password; token = tokens.token; }; }; }
    FIXEOF
    git -C config init -q
    git -C config branch -M main
    git -C config -c protocol.file.allow=always submodule add -q "$work/secrets-repo" secrets
    git -C config add -A
    git -C config -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm init

    # bare public remote
    git init -q --bare "$work/public.git"

    # assemble + push using the pure-built mock tree
    nu ${tools}/publish-tree.nu ${mockTree} "$work/config" "$work/public.git" public

    # clone the public repo and assert the security invariants
    git clone -q "$work/public.git" "$work/clone"
    git -C "$work/clone" checkout -q -b public origin/public

    test ! -e "$work/clone/.gitmodules"
    test ! -d "$work/clone/secrets/.git"
    grep -q 'password = "mock"' "$work/clone/secrets/wifi.nix"
    test "$(cat "$work/clone/secrets/wifi.nix" | grep -c 'hunter2')" -eq 0
    # function secret stays a function in the public repo
    grep -q '{ lib, pkgs, ... }:' "$work/clone/secrets/tokens.nix"
    grep -q 'token = "mock"' "$work/clone/secrets/tokens.nix"
    test "$(cat "$work/clone/secrets/tokens.nix" | grep -c 'hunter2')" -eq 0
    test "$(cat "$work/clone/secrets/tokens.nix" | grep -c 'hello')" -eq 0

    echo "check-publish: ok"
    touch $out
  ''
