{
  lib,
  pkgs,
  wlib,
  ...
}:
{
  imports = [ wlib.modules.default ];

  # Zellij can save settings from its UI. Let it manage its normal user config
  # while the wrapper is used for trying out the terminal.
  config.package = lib.mkDefault pkgs.zellij;
}
