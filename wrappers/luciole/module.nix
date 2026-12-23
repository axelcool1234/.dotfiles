{
  config,
  lib,
  pkgs,
  wlib,
  ...
}:
let
  toml = pkgs.formats.toml { };
  rawConfig = toml.generate "luciole-config.toml" config.settings;
in
{
  imports = [ wlib.modules.default ];

  options.settings = lib.mkOption {
    inherit (toml) type;
    default = { };
    description = "Luciole settings for the validated base config.toml.";
  };

  config = {
    package = lib.mkDefault pkgs.luciole;

    # Send both D-Bus activation services through the same wrapper as the CLI.
    filesToPatch = [
      "share/applications/*.desktop"
      "share/dbus-1/services/*.service"
    ];

    passthru = (config.package.passthru or { }) // {
      generatedConfig = pkgs.runCommand "luciole-config.toml" { } ''
        ${lib.getExe config.package} config validate ${rawConfig}
        cp ${rawConfig} "$out"
      '';
    };
  };
}
