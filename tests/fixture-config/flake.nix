{
  description = "fixture config repo used to test nixpkgs input injection";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let system = builtins.currentSystem;
    in { lib = { system = system; }; };
}
