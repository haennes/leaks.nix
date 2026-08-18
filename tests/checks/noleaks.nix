# .noleaks.nix: alphabetize/compact/replace/recurse
{ pkgs, lib, noleaksVerifyResult, noleaksTree, tools, ... }:

pkgs.runCommand "check-noleaks" { } ''
  set -euxo pipefail
  exec > >(tee "$TMPDIR/trace.log") 2>&1

  ${lib.optionalString (!noleaksVerifyResult.ok) ''
    echo "noleaks verify failed: ${builtins.toJSON noleaksVerifyResult.errors}" >&2
    exit 1
  ''}

  # root folder."." alphabetize: filea/fileb -> a.nix/b.nix
  grep -q '{ alpha = 0; }' ${noleaksTree}/a.nix
  grep -q '{ beta = 0; }' ${noleaksTree}/b.nix
  test ! -e ${noleaksTree}/filea.nix
  test ! -e ${noleaksTree}/fileb.nix

  # folder file alphabetize keeps extensions
  cmp ${noleaksTree}/alphabetized/a.age ${tools}/mock.age
  cmp ${noleaksTree}/alphabetized/b.age ${tools}/mock.age
  test ! -e ${noleaksTree}/alphabetized/first.age
  test ! -e ${noleaksTree}/alphabetized/second.age

  # compact: one file per extension, first-by-name winner (bar < foo)
  grep -q '{ foo = 0; }' ${noleaksTree}/compact/a.nix
  cmp ${noleaksTree}/compact/a.age ${tools}/mock.age
  grep -q 'mock' ${noleaksTree}/compact/a
  grep -q 'mock' ${noleaksTree}/compact/b
  test ! -e ${noleaksTree}/compact/foo.nix
  test ! -e ${noleaksTree}/compact/bar.nix
  test ! -e ${noleaksTree}/compact/baz.age
  test ! -e ${noleaksTree}/compact/plain1
  test ! -e ${noleaksTree}/compact/plain2

  # compact with a replace-block winner
  grep -q '{ foo = 0; }' ${noleaksTree}/compact-replace/a.nix
  test ! -e ${noleaksTree}/compact-replace/b.nix

  # folder compact: winner = subfolder containing a replace block
  grep -q 'token = "mock"' ${noleaksTree}/folders/a/secret.nix
  test ! -e ${noleaksTree}/folders/keepme
  test ! -e ${noleaksTree}/folders/dropme

  # recurse: folder."./inner" applies below inner
  grep -q '{ f = 0; }' ${noleaksTree}/recurse/inner/a/f.nix
  grep -q '{ g = 0; }' ${noleaksTree}/recurse/inner/b/g.nix
  test ! -e ${noleaksTree}/recurse/inner/one
  test ! -e ${noleaksTree}/recurse/inner/two

  # config replace (inline ignored for .txt) + verbatim real text for .nix
  grep -q '^password = config-won$' ${noleaksTree}/replace/conf.txt
  ! grep -q '^password = hunter2$' ${noleaksTree}/replace/conf.txt
  # to-line comment still present (inline block not processed for .txt)
  grep -q '^# leaks.nix replace start$' ${noleaksTree}/replace/conf.txt
  grep -q '^# leaks.nix replace with$' ${noleaksTree}/replace/conf.txt
  grep -q '^# password = mock$' ${noleaksTree}/replace/conf.txt
  grep -q '^# leaks.nix replace end$' ${noleaksTree}/replace/conf.txt
  grep -q 'password = "mock"' ${noleaksTree}/replace/data.nix
  grep -q 'mock' ${noleaksTree}/replace/other.txt

  # auto rename pairs rewrite references in verbatim files
  grep -q 'a.age' ${noleaksTree}/refs/uses.nix
  ! grep -q 'first.age' ${noleaksTree}/refs/uses.nix

  # marker files never emitted
  test ! -e ${noleaksTree}/.noleaks.nix
  test ! -e ${noleaksTree}/replace/.noleaks.nix

  echo "check-noleaks: ok"
  touch $out
''
