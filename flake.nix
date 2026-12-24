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
      mockify = args: import ./tools/mockify.nix ({ nixpkgs = nixpkgs; system = system; } // args);
      verify = args: import ./tools/verify.nix ({ nixpkgs = nixpkgs; system = system; } // args);
      fixture = ./tests/fixture;
      fixtureNoleaks = ./tests/fixture-noleaks;
      fixtureBadSchema = ./tests/fixture-bad-schema;
      fixtureBadMulti = ./tests/fixture-bad-multi;
      fixtureConfig = ./tests/fixture-config;

      fixtureMock = mockify { src = fixture; };
      noleaksMock = mockify { src = fixtureNoleaks; };

      # Materialize a mockify tree in the store.
      mkMockTree = name: mock:
        pkgs.runCommand name { } (
          lib.concatStringsSep "\n" (lib.mapAttrsToList (rel: content:
            let
              src =
                if content == "__MOCK_AGE__" then ./tools/mock.age
                else builtins.toFile "mock-${lib.replaceStrings [ "/" ] [ "_" ] rel}" content;
            in
            "install -D -m 0644 ${src} \"$out/${rel}\"") mock.tree)
        );

      mockTree = mkMockTree "mock-secrets" fixtureMock;
      noleaksTree = mkMockTree "mock-secrets-noleaks" noleaksMock;

      # Pure structural equality between fixture and its mock.
      verifyResult = verify { src = fixture; mock = mockTree; mapping = fixtureMock.files; dropped = fixtureMock.dropped; };
      noleaksVerifyResult = verify { src = fixtureNoleaks; mock = noleaksTree; mapping = noleaksMock.files; dropped = noleaksMock.dropped; };

      # agenix rules for the mock .age blob (used by the VM decrypt check).
      rulesFile = pkgs.writeText "mock-rules.nix" ''
        { "service.age".publicKeys = [ (builtins.readFile ${tools}/mock-ssh-key.pub) ]; }
      '';

      mkApp = name: {
        type = "app";
        program = "${pkgs.writeShellScript "leaks-${name}" ''
          export LEAKS_NIXPKGS="${pkgs.path}"
          exec ${pkgs.nushell}/bin/nu "${tools}/${name}.nu" "$@"
        ''}";
      };

      # Shared context handed to the extracted checks in tests/checks/.
      ctx = {
        inherit
          pkgs lib nixpkgs system tools agenix
          fixture fixtureNoleaks fixtureBadSchema fixtureBadMulti fixtureConfig
          mockify verify mockTree noleaksTree verifyResult noleaksVerifyResult rulesFile;
      };
    in
    {
      # systemd user oneshot that installs the pre-push hook into a list of repos,
      # pointing the hook at this flake's store path (GC-rooted per repo by install-hooks)
      homeManagerModules.default = import ./hm-module.nix self;

      apps.${system} = {
        mockify = mkApp "mockify";
        verify = mkApp "verify";
        publish-public = mkApp "publish-public";
        install-hooks = mkApp "install-hooks";
      };

      checks.${system} = {
        debug = import ./tests/checks/debug.nix ctx;
        mockify = import ./tests/checks/mockify.nix ctx;
        noleaks = import ./tests/checks/noleaks.nix ctx;
        noleaks-fail = import ./tests/checks/noleaks-fail.nix ctx;
        inject-nixpkgs = import ./tests/checks/inject-nixpkgs.nix ctx;
        hook = import ./tests/checks/hook.nix ctx;
        submodule = import ./tests/checks/submodule.nix ctx;
        agenix-decrypt = import ./tests/checks/agenix-decrypt.nix ctx;
        publish = import ./tests/checks/publish.nix ctx;
      };
    };
}
