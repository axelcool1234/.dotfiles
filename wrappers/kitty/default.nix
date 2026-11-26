{
  config,
  hostVars,
  lib,
  pkgs,
  selfPkgs,
  ...
}:
let
  useNoctaliaTheme = hostVars.desktopShell == "noctalia";
  enableKittyScrollback = hostVars.hostName != null && hostVars.editor == "neovim";
  terminalFont = hostVars.fonts.terminal;
  symbolFont = hostVars.fonts.symbols;
  styles = terminalFont.styles;
  features = terminalFont.features;

  fontSpec =
    style: postscriptName:
    "family=${lib.escapeShellArg terminalFont.family}"
    + lib.optionalString (style != null) " style=${lib.escapeShellArg style}"
    + lib.optionalString (
      style == null && postscriptName != null
    ) " postscript_name=${lib.escapeShellArg postscriptName}"
    + lib.optionalString (
      features != [ ]
    ) " features=${lib.escapeShellArg (lib.concatStringsSep " " features)}";
in
{
  imports = [ ./module.nix ];

  config = {
    env.KITTY_CONFIG_DIRECTORY = dirOf config."kitty.conf".path;

    settings = {
      # The shell program to execute and the editor to use.
      shell = lib.getExe selfPkgs.environment;
      editor = lib.getExe selfPkgs.${hostVars.editor};

      # Centralize terminal typography so wrapped terminal apps inherit the
      # same monospace choice.
      font_family = fontSpec styles.regular terminalFont.postscriptName;
      bold_font = lib.mkIf (styles.bold != null) (fontSpec styles.bold null);
      italic_font = lib.mkIf (styles.italic != null) (fontSpec styles.italic null);
      bold_italic_font = lib.mkIf (styles.boldItalic != null) (fontSpec styles.boldItalic null);
      disable_ligatures = "never";
      symbol_map = [
        "U+e738,U+e256,U+db82,U+df37,U+2615,U+279c,U+2718,U+21e1,U+2638,U+25ac ${symbolFont.family}"
        "U+23FB-U+23FE,U+2665,U+26A1,U+2B58,U+E000-U+E00A,U+E0A0-U+E0A3,U+E0B0-U+E0D4,U+E200-U+E2A9,U+E300-U+E3E3,U+E5FA-U+E6AA,U+E700-U+E7C5,U+EA60-U+EBEB,U+F000-U+F2E0,U+F300-U+F32F,U+F400-U+F4A9,U+F500-U+F8FF,U+F0001-U+F1AF0 ${symbolFont.family}"
      ];

      # Disable cursor blinking.
      cursor_blink_interval = 0;

      # Tabs are shown as a continuous line with fancy separators.
      tab_bar_style = "powerline";
      tab_powerline_style = "round";

      # Allow other programs to control Kitty remotely.
      allow_remote_control = "yes";

      listen_on = lib.mkIf enableKittyScrollback ''unix:${"$"}{XDG_RUNTIME_DIR}/kitty-scrollback'';

      # Enable shell integration features for interactive shells.
      shell_integration = "enabled";

      action_alias = lib.mkIf enableKittyScrollback "kitty_scrollback_nvim kitten ${pkgs.vimPlugins.kitty-scrollback-nvim}/python/kitty_scrollback_nvim.py";

      # Keymap.
      map = [
        "ctrl+t new_tab_with_cwd"
        "ctrl+shift+t send_key ctrl+t"
        "ctrl+shift+n no_op"
        "ctrl+h previous_tab"
        "ctrl+l next_tab"
      ]
      ++ lib.optionals enableKittyScrollback [
        "ctrl+g send_key ctrl+g"
        "ctrl+shift+g kitty_scrollback_nvim"
        "ctrl+alt+g kitty_scrollback_nvim --config ksb_builtin_last_cmd_output"
      ]
      ++ lib.optionals (!enableKittyScrollback) [
        "ctrl+g launch --title=scrollback --type=overlay --stdin-source=@screen_scrollback ${lib.getExe selfPkgs.${hostVars.editor}}"
      ];
    } // lib.optionalAttrs (terminalFont.size != null) {
      font_size = terminalFont.size;
    };

    # Noctalia handles Kitty's theme.
    extraSettings = lib.mkAfter (lib.optionalString useNoctaliaTheme ''
      include ~/.config/kitty/themes/noctalia.conf
    '');
  };
}
