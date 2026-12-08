{ inputs, myLib, ... }:
myLib.forAllSystems inputs (
  { pkgs, ... }:
  {
    default = pkgs.mkShell {
      packages = [
        pkgs.nixd
        pkgs.nixfmt
        pkgs.lua-language-server
      ];
    };
  }
)
