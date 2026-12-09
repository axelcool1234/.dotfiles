{ lib, ... }:
let
  fontCatalog = import ./fonts { inherit lib; };

  selectedFonts = {
    ui = fontCatalog.jetbrains.variants.standard;
    monospace = fontCatalog.jetbrains.variants.nerdMono;
    terminal = fontCatalog.jetbrains.variants.nerdMono;
    inherit (fontCatalog.fallbacks.variants) emoji symbols;
  };

  # Reuse the common option fragments across multiple font role submodules.
  # This keeps the schema consistent without repeating the same mkOption blocks.
  familyOption = {
    family = lib.mkOption {
      type = lib.types.str;
      description = "Font family name exposed to applications and fontconfig.";
    };
  };

  sizeOption = {
    # Some consumers need an explicit size, while other roles like emoji and
    # symbols do not.
    size = lib.mkOption {
      type = lib.types.nullOr lib.types.number;
      default = null;
      description = "Optional default point size for consumers that need one.";
    };
  };

  packageAttrPathOption = {
    # The catalog stays as pure data, so package lookup is deferred until the
    # host-side fonts feature resolves these nixpkgs attr paths.
    packageAttrPath = lib.mkOption {
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = null;
      example = [
        "nerd-fonts"
        "jetbrains-mono"
      ];
      description = "Path inside nixpkgs for the package that provides this font.";
    };
  };

  postscriptNameOption = {
    # Only some terminal fonts need this.
    postscriptName = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional PostScript name for consumers such as Kitty.";
    };
  };

  fontRoleOptions =
    familyOption
    // sizeOption
    // packageAttrPathOption
    // postscriptNameOption
    // {
      features = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "+ss01"
          "+ss03"
        ];
        description = "OpenType features in HarfBuzz syntax.";
      };
    };

  terminalStyleOption = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "Medium Italic";
    description = "Exact font style name for this Kitty face. Defaults to Kitty's automatic selection.";
  };

  fontRoleType = lib.types.submodule { options = fontRoleOptions; };

  terminalFontRoleType = lib.types.submodule {
    options = fontRoleOptions // {
      styles = lib.mkOption {
        type = lib.types.submodule {
          options = {
            regular = terminalStyleOption;
            bold = terminalStyleOption;
            italic = terminalStyleOption;
            boldItalic = terminalStyleOption;
          };
        };
        default = { };
        description = "Font styles to use for Kitty's four text faces.";
      };
    };
  };

  familyOnlyFontRoleType = lib.types.submodule {
    # Fallback roles are only used for family-level lookup, so they do not need
    # explicit sizes.
    options = familyOption // packageAttrPathOption;
  };
in
{
  options.preferences.defaults.aliases = {
    browser = lib.mkOption {
      type = lib.types.enum [ "glide-browser" ];
      default = "glide-browser";
      description = "Default browser package alias.";
    };

    editor = lib.mkOption {
      type = lib.types.enum [ "helix" "neovim" ];
      default = "neovim";
      description = "Default editor package alias.";
    };

    harness = lib.mkOption {
      type = lib.types.submodule {
        options = {
          input = lib.mkOption {
            type = lib.types.str;
            default = "wrappers";
            description = "Input name to source the harness package from.";
          };

          target = lib.mkOption {
            type = lib.types.str;
            default = "codex";
            description = "Package name inside the selected input.";
          };
        };
      };
      default = { };
      description = "Default harness package alias spec.";
    };

    music = lib.mkOption {
      type = lib.types.enum [ "pear-desktop" "spicetify" ];
      default = "pear-desktop";
      description = "Default music player package alias.";
    };

    # This alias feeds both the NixOS login shell and Kitty's shell wrapper.
    shell = lib.mkOption {
      type = lib.types.enum [
        "fish"
        "nushell"
      ];
      default = "nushell";
      description = "Default interactive shell package alias.";
    };

    terminal = lib.mkOption {
      type = lib.types.enum [ "kitty" "zellij-terminal" ];
      default = "zellij-terminal";
      description = "Default terminal package alias.";
    };

    compositor = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum [ "niri" ]);
      default = "niri";
      description = "Default compositor package alias.";
    };

    desktopShell = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum [ "noctalia" ]);
      default = "noctalia";
      description = "Default desktop shell package alias.";
    };
  };

  options.preferences.defaults.fonts = {
    ui = lib.mkOption {
      type = fontRoleType;
      default = selectedFonts.ui;
      description = "Default UI font for toolkit and desktop-facing applications.";
    };

    monospace = lib.mkOption {
      type = fontRoleType;
      default = selectedFonts.monospace;
      description = "Default fixed-width font for terminal-oriented applications.";
    };

    terminal = lib.mkOption {
      type = terminalFontRoleType;
      default = selectedFonts.terminal;
      description = "Terminal emulator font configuration.";
    };

    emoji = lib.mkOption {
      type = familyOnlyFontRoleType;
      default = selectedFonts.emoji;
      description = "Emoji fallback font.";
    };

    symbols = lib.mkOption {
      type = familyOnlyFontRoleType;
      default = selectedFonts.symbols;
      description = "Symbol fallback font for Nerd Font glyphs and icon-heavy prompts.";
    };
  };
}
