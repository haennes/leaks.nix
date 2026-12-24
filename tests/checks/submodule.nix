# submodule: secrets live in an initialized submodule
#
# A freshly cloned config repo has the `secrets` submodule UNinitialized
# (empty/missing dir); after `git submodule update --init` it is a real checkout
# whose root contains a `.git` file. The publish chain must handle both states
# identically and never leak the real submodule checkout into the public repo.
{ pkgs, nixpkgs, tools, fixture, fixtureConfig, ... }:

pkgs.testers.runNixOSTest {
  name = "submodule-publish";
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

    # private config repo (fixture-config flake, secrets submodule)
    machine.succeed("cp -r ${fixtureConfig}/. /tmp/work/config/")
    machine.succeed("chmod -R u+w /tmp/work/config")
    machine.succeed("git -C /tmp/work/config init -q")
    machine.succeed("git -C /tmp/work/config branch -M main")
    machine.succeed("git -C /tmp/work/config -c protocol.file.allow=always submodule add -q /tmp/work/secrets-repo secrets")
    machine.succeed("git -C /tmp/work/config add -A")
    machine.succeed("git -C /tmp/work/config -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm init")

    # a FRESH clone, then initialize the submodule the way a real user does
    machine.succeed("git clone -q /tmp/work/config /tmp/work/clone")
    machine.succeed("git -C /tmp/work/clone -c protocol.file.allow=always submodule update --init")
    machine.succeed("test -e /tmp/work/clone/secrets/.git")
    machine.succeed("grep -q hunter2 /tmp/work/clone/secrets/wifi.nix")

    # bare public remote + hook installed in the clone
    machine.succeed("git init -q --bare /tmp/work/public.git")
    machine.succeed("nu ${tools}/install-hooks.nu /tmp/work/clone")
    machine.succeed("git -C /tmp/work/clone config mockify.public-url /tmp/work/public.git")
    machine.succeed("git -C /tmp/work/clone config mockify.publish always")

    machine.succeed("git init -q --bare /tmp/work/private.git")
    machine.succeed("export LEAKS_NIXPKGS=${nixpkgs} && git -C /tmp/work/clone -c protocol.file.allow=always remote add private /tmp/work/private.git && git -C /tmp/work/clone -c protocol.file.allow=always push private main")

    # assert the public repo got mocked content, never the submodule
    machine.succeed("git clone -q /tmp/work/public.git /tmp/work/pubclone")
    machine.succeed("git -C /tmp/work/pubclone checkout -q -b public origin/public")
    machine.succeed("test ! -e /tmp/work/pubclone/.gitmodules")
    machine.succeed("test ! -d /tmp/work/pubclone/secrets/.git")
    machine.succeed("grep -q 'password = \"mock\"' /tmp/work/pubclone/secrets/wifi.nix")
    machine.succeed("test \"$(grep -c 'hunter2' /tmp/work/pubclone/secrets/wifi.nix)\" -eq 0")
    machine.succeed("test \"$(grep -c 'hunter2' /tmp/work/pubclone/secrets/tokens.nix)\" -eq 0")
  '';
}
