# .noleaks.nix hard errors
#
# compact groups with >1 replace block or differing schemas must abort during
# mockify evaluation. Requires a VM: sandboxed builders cannot run `nix eval`.
{ pkgs, tools, fixtureBadMulti, fixtureBadSchema, ... }:

pkgs.testers.runNixOSTest {
  name = "noleaks-abort";
  nodes.machine = { pkgs, ... }: {
    environment.systemPackages = [ pkgs.nushell pkgs.nix ];
    nix.settings.experimental-features = [ "nix-command" "flakes" ];
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")

    # two replace blocks in one compact group -> hard error
    machine.succeed("set +e; nix eval --impure --json --expr 'import ${tools}/mockify.nix { src = ${fixtureBadMulti}; }' >/dev/null 2>/tmp/badmulti.err; echo $? > /tmp/badmulti.code")
    machine.succeed("test \"$(cat /tmp/badmulti.code)\" -ne 0")
    machine.succeed("grep -q 'at most one allowed per compact group' /tmp/badmulti.err")

    # differing schema in one compact group -> hard error
    machine.succeed("set +e; nix eval --impure --json --expr 'import ${tools}/mockify.nix { src = ${fixtureBadSchema}; }' >/dev/null 2>/tmp/badschema.err; echo $? > /tmp/badschema.code")
    machine.succeed("test \"$(cat /tmp/badschema.code)\" -ne 0")
    machine.succeed("grep -q 'differing schema' /tmp/badschema.err")
  '';
}
