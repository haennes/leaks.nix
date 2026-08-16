# mockify.nu debug output gating
#
# MOCKIFY_DEBUG=1 enables stderr trace lines in the nushell tools; unset they
# must stay silent. Runs in a VM because mockify.nu spawns `nix eval`
# (forbidden in sandboxed builders).
{ pkgs, nixpkgs, tools, fixture, ... }:

pkgs.testers.runNixOSTest {
  name = "mockify-debug";
  nodes.machine = { pkgs, ... }: {
    environment.systemPackages = [ pkgs.git pkgs.nushell pkgs.nix ];
    nix.settings.experimental-features = [ "nix-command" "flakes" ];
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed("mkdir -p /tmp/work")
    machine.succeed("cp -r ${fixture}/. /tmp/work/secrets/")
    machine.succeed("chmod -R u+w /tmp/work/secrets")

    # debug off: tool still works, output is correct, stderr silent
    machine.succeed("cd /tmp/work && LEAKS_NIXPKGS=${nixpkgs} nu ${tools}/mockify.nu /tmp/work/secrets /tmp/work/out-quiet 2>/tmp/work/quiet.err")
    machine.succeed("test \"$(grep -c 'DEBUG' /tmp/work/quiet.err)\" -eq 0")
    machine.succeed("grep -q 'mock' /tmp/work/out-quiet/keys.txt")
    machine.succeed("grep -q 'machine = \"mock\"' /tmp/work/out-quiet/machine.nix")
    machine.succeed("grep -q 'password = \"mock\"' /tmp/work/out-quiet/wifi.nix")

    # debug on: DEBUG lines present, same output
    machine.succeed("cd /tmp/work && LEAKS_NIXPKGS=${nixpkgs} MOCKIFY_DEBUG=1 nu ${tools}/mockify.nu /tmp/work/secrets /tmp/work/out-loud 2>/tmp/work/loud.err")
    machine.succeed("test \"$(grep -c 'mockify DEBUG' /tmp/work/loud.err)\" -gt 0")
    machine.succeed("diff -r /tmp/work/out-quiet /tmp/work/out-loud")

    # exit codes: debug must not mask a failure
    machine.succeed("set +e; cd /tmp/work && LEAKS_NIXPKGS=${nixpkgs} MOCKIFY_DEBUG=1 nu ${tools}/mockify.nu /tmp/work/missing /tmp/work/nope >/dev/null 2>/tmp/work/fail.err; echo $? > /tmp/work/fail.code")
    machine.succeed("test \"$(cat /tmp/work/fail.code)\" -ne 0")
  '';
}
