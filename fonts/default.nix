{ lib }:
let
  importTree = import ../lib/import-tree.nix { inherit lib; };
in
lib.mapAttrs (_: import) (importTree.entries ./.)
