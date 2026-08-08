{
  description = "Mock secrets mirroring for safe public Hydra builds";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    agenix.url = "github:ryantm/agenix";
  };

  outputs = { self, nixpkgs, agenix }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      lib = nixpkgs.lib;

      tools = ./tools;
      mockify = import ./tools/mockify.nix;
      verify = import ./tools/verify.nix;
      fixture = ./tests/fixture;

      # The mock tree materialized in the store, built purely from mockify.nix.
      mockTree = pkgs.runCommand "mock-secrets" { } (
        lib.concatStringsSep "\n" (lib.mapAttrsToList (rel: content:
          let
            src =
              if content == "__MOCK_AGE__" then ./tools/mock.age
              else builtins.toFile "mock-${lib.replaceStrings [ "/" ] [ "_" ] rel}" content;
          in
          "install -D -m 0644 ${src} \"$out/${rel}\"") (mockify { src = fixture; }))
      );

      # Pure structural equality between fixture and its mock.
      verifyResult = verify { src = fixture; mock = mockTree; };

      # agenix rules for the mock .age blob (used by the VM decrypt check).
      rulesFile = pkgs.writeText "mock-rules.nix" ''
        { "service.age".publicKeys = [ (builtins.readFile ${tools}/mock-ssh-key.pub) ]; }
      '';

      mkApp = name: {
        type = "app";
        program = "${pkgs.writeShellScript "leaks-${name}" ''
          exec ${pkgs.nushell}/bin/nu "${tools}/${name}.nu" "$@"
        ''}";
      };
    in
    {
      apps.${system} = {
        mockify = mkApp "mockify";
        verify = mkApp "verify";
        publish-public = mkApp "publish-public";
        install-hooks = mkApp "install-hooks";
      };

      checks.${system} = {
        # --- core: pure mockify + verify -------------------------------
        # (agenix decrypt of the mock .age is validated in the VM test
        #  "agenix-decrypt"; sandboxed builders cannot run `nix` inside
        #  agenix, and nested nix is forbidden by design.)
        mockify = pkgs.runCommand "check-mockify" { } ''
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

          # every .age mock is the committed agenix blob
          cmp ${mockTree}/service.age ${tools}/mock.age

          echo "check-mockify: ok"
          touch $out
        '';

        # --- agenix decrypt inside a NixOS VM ---------------------------
        # The VM has a writable store state, so agenix can spawn
        # nix-instantiate. Decrypts the mock .age blob to "mock".
        agenix-decrypt = pkgs.testers.runNixOSTest {
          name = "agenix-decrypt";
          nodes.machine = { ... }: {
            environment.systemPackages = [ agenix.packages.${system}.default ];
          };
          testScript = ''
            machine.wait_for_unit("multi-user.target")
            machine.succeed(
                "cd ${mockTree} && RULES=${rulesFile} agenix -i ${tools}/mock-ssh-key -d service.age > /tmp/got"
            )
            machine.succeed("test \"$(cat /tmp/got)\" = \"mock\"")
          '';
        };

        # --- publish: git assembly + push, no nix eval --------------------
        publish = pkgs.runCommand "check-publish"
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
            { outputs = { self }:
                let wifi = import ./secrets/wifi.nix;
                in { lib = { mockPassword = wifi.password; }; }; }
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

            echo "check-publish: ok"
            touch $out
          '';
      };
    };
}
