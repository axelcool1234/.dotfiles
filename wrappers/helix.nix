{
  hostVars,
  wlib,
  pkgs,
  selfPkgs,
  inputs,
  lib,
  system,
  ...
}:
let
  useNoctaliaTheme = hostVars.desktopShell == "noctalia";
in
{
  imports = [ wlib.wrapperModules.helix ];

  config = {
    package = inputs.modded-helix.packages.${system}.default;

    # Helix's terminal-code clipboard backend can copy in Kitty, but paste is
    # unreliable and it breaks entirely when Helix is spawned from Lazygit.
    # Keep wl-copy/wl-paste available in the wrapper so the Wayland backend can
    # be used consistently on the desktop host.
    runtimePkgs = [
      pkgs.wl-clipboard
      pkgs.nixd
      pkgs.nixfmt
    ];

    escapingFunction = wlib.escapeShellArgWithEnv;

    # Helix reads languages.toml from the generated config directory. Keep the
    # live Noctalia theme visible through Helix's runtime search path.
    envDefault.HELIX_RUNTIME = lib.mkIf useNoctaliaTheme ''${"$"}HOME/.config/helix'';

    languages = {
      language = [
        {
          name = "nix";
          language-servers = [ "nixd" ];
          roots = [
            "flake.nix"
            "flake.lock"
            "shell.nix"
          ];
          formatter.command = "nixfmt";
        }
      ];
      language-server.nixd = {
        command = "nixd";
        # nixd requests the named `nixd` section over workspace/configuration.
        config.nixd = import ./nixd/settings.nix {
          inherit (inputs) nixpkgs;
          inherit (hostVars) hostName;
        };
      };
    };

    settings = lib.mkMerge [
      (lib.mkIf useNoctaliaTheme {
        theme = "noctalia";
      })
      {
      editor = {
        clipboard-provider = "wayland";
        scrolloff = 8;
        auto-pairs = false;
        insert-final-newline = false;
        mouse = false;
        color-modes = true;
        bufferline = "always";
        line-number = "relative";
        popup-border = "all";
        shell = [
          (lib.getExe pkgs.${hostVars.shell})
          "-c"
        ];
        idle-timeout = 0;
        end-of-line-diagnostics = "disable";
        enable-focus-dimmer = true;

        inline-diagnostics = {
          cursor-line = "disable";
        };

        lsp = {
          display-messages = true;
          display-inlay-hints = true;
          display-progress-messages = true;
        };

        indent-guides.render = true;

        whitespace.render = {
          space = "none";
          tab = "all";
          nbsp = "all";
          nnbsp = "all";
          newline = "all";
        };
      };

      keys = {
        insert = {
          "C-space" = "completion";
        };

        normal = {
          # Buffer binds (test)
          H = "goto_previous_buffer"; # Move to left buffer
          L = "goto_next_buffer"; # Move to right buffer
          g.q = ":bc"; # Close buffer
          g.Q = ":bc!"; # Close buffer with unsaved changed
          g.w = "goto_word_flash"; # Better jump motion
          g.k = "goto_hover"; # Jump into hover

          # jjui integration
          "C-j" = [
            ":write-all"
            ":new"
            ":insert-output ${lib.getExe selfPkgs.jjui}"
            ":sh printf \"\\x1b[?1049h\" > /dev/tty"
            ":buffer-close!"
            ":redraw"
            ":reload-all"
            ":set mouse false"
            ":set mouse true"
          ];

          # Scooter integration
          "C-r" = [
            ":write-all"
            ":insert-output ${lib.getExe pkgs.scooter} out> /dev/tty"
            ":redraw"
            ":reload-all"
          ];

          # Yaziao integration
          "-" = [
            ":sh rm -f /tmp/helix-yazi"
            ":insert-output ${lib.getExe selfPkgs.yazi} \"%{buffer_name}\" --chooser-file=/tmp/helix-yazi"
            ":sh printf \"\\x1b[?1049h\\x1b[?2004h\" > /dev/tty"
            ":open %sh{cat /tmp/helix-yazi}"
            ":redraw"
          ];

          # Remaps
          x = "extend_line";
        };

        select = {
          x = "extend_line";
          g.w = "extend_to_word_flash";
        };
      };
      }
    ];
  };
}
