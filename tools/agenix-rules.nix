# agenix rules file for the dedicated mock SSH keypair.
# Used to pre-encrypt the "mock" blob stored in ./mock.age.
# Anyone with the published private key (./mock-ssh-key) can decrypt mocks
# and confirm they contain only the literal text "mock".

{ "tools/mock.age".publicKeys = [ (builtins.readFile ./mock-ssh-key.pub) ]; }
