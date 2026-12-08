{
  config,
  lib,
  pkgs,
  wlib,
  ...
}:
let
  # A plain Nushell wrapper can skip the completion derivation entirely.
  hasCompletions = config.completionPackages != { };
  completions = import ./completions.nix {
    inherit lib pkgs;
    nushell = config.package;
    inherit (config) completionPackages completionSources;
  };
in
{
  # Upstream supplies the executable wrapper and the config.nu and env.nu
  # options. This module adds the optional build-time completion step.
  imports = [ wlib.wrapperModules.nushell ];

  options.completionPackages = lib.mkOption {
    type = lib.types.attrsOf (lib.types.nullOr lib.types.package);
    default = { };
    description = ''
      External commands to generate completions for, keyed by executable name.
      A package contributes its completion files, man pages, and executable.
      Use null to generate from installed completion specifications alone.
    '';
  };

  options.completionSources = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.listOf (
        lib.types.enum [
          "carapace"
          "fish"
          "zsh"
          "man"
          "help"
        ]
      )
    );
    default = { };
    description = "Override the ordered sources for individual generated completions by command name.";
  };

  config = lib.mkIf hasCompletions {
    # Define generated externs before user configuration so subsequent
    # definitions and native autoload files can take precedence.
    "config.nu".content = lib.mkBefore ''
      source ${completions}/completions.nu
    '';

    # Use Nushell's normal vendor discovery. Appending the generated share
    # directory gives existing XDG entries priority in autoload order.
    envDefault.XDG_DATA_DIRS = "/usr/local/share:/usr/share";
    suffixVar = [
      [
        "XDG_DATA_DIRS"
        ":"
        "${completions}/share"
      ]
    ];
  };
}
