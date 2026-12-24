# pre-push hook end-to-end in a NixOS VM
#
# install-hooks.nu symlinks tools/pre-push.nu into .git/hooks/pre-push. git
# executes the hook via that symlink, so $env.CURRENT_FILE points at
# .git/hooks/pre-push — the hook must resolve its real location to find
# tools/publish-public.nu (it is NOT copied next to the hook). Runs in a VM
# because the hook chain spawns `nix eval` (mockify), which sandboxed builders
# cannot do.
{ pkgs, nixpkgs, tools, fixture, fixtureConfig, ... }:

pkgs.testers.runNixOSTest {
  name = "pre-push-hook";
  nodes.machine = { pkgs, ... }: {
    environment.systemPackages = [ pkgs.git pkgs.nushell pkgs.nix ];
    nix.settings.experimental-features = [ "nix-command" "flakes" ];
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")

    # private secrets repo (git) from the fixture
    machine.succeed("mkdir -p /tmp/work")
    machine.succeed("cp -r ${fixture}/. /tmp/work/secrets-repo/")
    machine.succeed("git -C /tmp/work/secrets-repo init -q")
    machine.succeed("git -C /tmp/work/secrets-repo add -A")
    machine.succeed("git -C /tmp/work/secrets-repo -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm init")

    # private config repo with the fixture-config flake + secrets submodule
    machine.succeed("cp -r ${fixtureConfig}/. /tmp/work/config/")
    machine.succeed("chmod -R u+w /tmp/work/config")
    machine.succeed("git -C /tmp/work/config init -q")
    machine.succeed("git -C /tmp/work/config branch -M main")
    machine.succeed("git -C /tmp/work/config -c protocol.file.allow=always submodule add -q /tmp/work/secrets-repo secrets")
    machine.succeed("git -C /tmp/work/config add -A")
    machine.succeed("git -C /tmp/work/config -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm init")

    # bare public remote
    machine.succeed("git init -q --bare /tmp/work/public.git")

    # install the pre-push hook the way install-hooks.nu does
    machine.succeed("nu ${tools}/install-hooks.nu /tmp/work/config")

    # point the hook at the public repo
    machine.succeed("git -C /tmp/work/config config mockify.public-url /tmp/work/public.git")
    machine.succeed("git -C /tmp/work/config config mockify.publish always")

    # regression (finding 1): pushing the private repo to the public URL is refused
    machine.succeed("! git -C /tmp/work/config -c protocol.file.allow=always push /tmp/work/public.git main 2>&1 | grep -q 'refusing to push the private repo'")

    # push the private repo to a private remote -> pre-push hook publishes to
    # mockify.public-url. LEAKS_NIXPKGS short-circuits resolve-nixpkgs (the flake
    # input is already in the store); the injection path is covered by inject-nixpkgs.
    machine.succeed("git init -q --bare /tmp/work/private.git")
    machine.succeed("export LEAKS_NIXPKGS=${nixpkgs} && git -C /tmp/work/config -c protocol.file.allow=always remote add origin /tmp/work/private.git && git -C /tmp/work/config -c protocol.file.allow=always push origin main")

    # assert the public repo got the mocked content, no real bytes
    machine.succeed("git clone -q /tmp/work/public.git /tmp/work/clone")
    machine.succeed("git -C /tmp/work/clone checkout -q -b public origin/public")
    machine.succeed("test ! -e /tmp/work/clone/.gitmodules")
    machine.succeed("test ! -d /tmp/work/clone/secrets/.git")
    machine.succeed("grep -q 'password = \"mock\"' /tmp/work/clone/secrets/wifi.nix")
    machine.succeed("grep -q '{ lib, pkgs, ... }:' /tmp/work/clone/secrets/tokens.nix")
    machine.succeed("grep -q 'token = \"mock\"' /tmp/work/clone/secrets/tokens.nix")
    machine.succeed("grep -q 'keyPath = \"./mocked\"' /tmp/work/clone/secrets/machine.nix")
    machine.succeed("grep -q 'config: \"./mocked\"' /tmp/work/clone/secrets/posconfig.nix")
    machine.succeed("test \"$(grep -c 'hunter2' /tmp/work/clone/secrets/tokens.nix)\" -eq 0")
    machine.succeed("test \"$(grep -c 'hunter2' /tmp/work/clone/secrets/wifi.nix)\" -eq 0")
  '';
}
