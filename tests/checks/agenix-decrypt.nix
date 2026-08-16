# agenix decrypt inside a NixOS VM
#
# The VM has a writable store state, so agenix can spawn nix-instantiate.
# Decrypts the mock .age blob to "mock".
{ pkgs, system, agenix, mockTree, rulesFile, tools, ... }:

pkgs.testers.runNixOSTest {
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
}
