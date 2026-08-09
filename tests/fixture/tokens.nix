{ lib, pkgs, ... }: {
  binary = "${pkgs.hello}/bin/hello";
  token = lib.toUpper "hunter2";
  count = 3;
  ratio = 1.5;
  flag = true;
  nada = null;
  list = [ "a" "b" ];
}
