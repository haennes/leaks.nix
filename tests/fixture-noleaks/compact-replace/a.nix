# leaks.nix replace start
foo = 1
# leaks.nix replace with
foo = 0
# leaks.nix replace end
{ foo = 1; }
