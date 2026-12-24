# Home Manager module: installs the leaks.nix pre-push hook into a list of config
# repos at login. The hook points into this flake's own store path (self), so it
# keeps working across nix gc; install-hooks registers a GC root per repo.
self:
{ config, lib, pkgs, ... }:
let
  cfg = config.services.leaks-hooks;
  nu = "${pkgs.nushell}/bin/nu";
  tools = "${self}/tools";
in
{
  options.services.leaks-hooks = {
    enable = lib.mkEnableOption "installing the leaks.nix pre-push hook at login";
    repos = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/home/me/dotfiles" ];
      description = "Absolute paths of config repos (git work trees) to install the hook into.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.user.services.leaks-install-hooks = {
      Unit.Description = "install leaks.nix pre-push hooks";
      Install.WantedBy = [ "default.target" ];
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        # install-hooks runs git and nix-store; publish runs tar/mktemp via the hook
        Path = [ pkgs.git pkgs.nix pkgs.gnutar pkgs.coreutils pkgs.nushell ];
        ExecStart = pkgs.writeShellScript "leaks-install-hooks" (lib.concatMapStrings (repo: ''
          ${nu} ${tools}/install-hooks.nu ${lib.escapeShellArg repo} || exit 1
        '') cfg.repos);
      };
    };
  };
}
