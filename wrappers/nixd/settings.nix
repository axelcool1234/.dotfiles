{ nixpkgs, hostName }:
let
  # Both editors start nixd in the workspace root. Check for this repo before
  # evaluating its flake so unrelated projects use ordinary NixOS options.
  workspace = ''
    let
      isDotfiles = builtins.pathExists ./outputs/nixosConfigurations.nix
        && builtins.pathExists ./flake.lock;
      flake = builtins.getFlake (toString ./.);
      nixpkgs = if isDotfiles then flake.inputs.nixpkgs else ${nixpkgs};
    in
  '';
  stockOptions = "(import (nixpkgs + \"/nixos\") { configuration = { }; }).options";
in
{
  formatting.command = [ "nixfmt" ];
  nixpkgs.expr = workspace + "import nixpkgs { config.allowUnfree = true; }";

  # Installed wrappers know their host, so Fermi and Legion each evaluate
  # their own module tree. Portable flake packages can use the stock options.
  options.nixos.expr =
    workspace
    + (
      if hostName == null then
        stockOptions
      else
        ''
          if isDotfiles && flake.nixosConfigurations ? ${builtins.toJSON hostName} then
            flake.nixosConfigurations.${builtins.toJSON hostName}.options
          else
            ${stockOptions}
        ''
    );
}
