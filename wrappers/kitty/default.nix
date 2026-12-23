{
  config,
  hostVars,
  lib,
  myLib,
  pkgs,
  selfPkgs,
  wlib,
  ...
}:
let
  useNoctaliaTheme = hostVars.desktopShell == "noctalia";
  enableKittyScrollback = hostVars.hostName != null && hostVars.editor == "neovim";
  editor = lib.getExe selfPkgs.${hostVars.editor};
  terminalFont = hostVars.fonts.terminal;
  symbolFont = hostVars.fonts.symbols;
  fontPackages = map (path: lib.getAttrFromPath path pkgs) (
    lib.unique (lib.filter (path: path != null) [ terminalFont.packageAttrPath symbolFont.packageAttrPath ])
  );
  bundleFonts = !hostVars.isNixosHost && pkgs.stdenv.hostPlatform.isLinux && fontPackages != [ ];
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
  imports = [ wlib.wrapperModules.kitty ];

  config = {
    # Keep Kitty's normal config lookup and allow callers to pass --config.
    flags."--config" = lib.mkForce false;
    constructFiles.kittyConfig.relPath = lib.mkForce "kitty.conf";
    env.KITTY_CONFIG_DIRECTORY = dirOf config.constructFiles.kittyConfig.path;
    passthru.generatedConfig = config.constructFiles.kittyConfig.outPath;

    # NixOS installs these families system-wide. Portable launches use a
    # Fontconfig file that adds both the text face and the symbol map's font.
    constructFiles.fontconfig = lib.mkIf bundleFonts {
      relPath = "etc/fonts/kitty-fonts.conf";
      content = myLib.fontconfigForPackages fontPackages;
    };
    envDefault.FONTCONFIG_FILE = lib.mkIf bundleFonts config.constructFiles.fontconfig.path;

    settings = {
      # The shell program to execute and the editor to use.
      shell = lib.getExe selfPkgs.environment;
      inherit editor;
      # The scrollback kitten looks up nvim through Kitty's executable search.
      exe_search_path = lib.mkIf enableKittyScrollback (dirOf editor);

      # Centralize terminal typography so wrapped terminal apps inherit the
      # same monospace choice.
      font_family = fontSpec styles.regular terminalFont.postscriptName;
      bold_font = lib.mkIf (styles.bold != null) (fontSpec styles.bold null);
      italic_font = lib.mkIf (styles.italic != null) (fontSpec styles.italic null);
      bold_italic_font = lib.mkIf (styles.boldItalic != null) (fontSpec styles.boldItalic null);
      disable_ligatures = "never";

      # Disable cursor blinking.
      cursor_blink_interval = 0;

      # Tabs are shown as a continuous line with fancy separators.
      tab_bar_style = "powerline";
      tab_powerline_style = "round";

      # The Neovim viewer and Nushell draft editor use a local Unix socket.
      allow_remote_control = lib.mkIf enableKittyScrollback "socket-only";
      listen_on = lib.mkIf enableKittyScrollback ''unix:${"$"}{XDG_RUNTIME_DIR}/kitty-scrollback'';

      # Keep the usual interactive scrollback and retain older output for
      # the Neovim viewer in Kitty's separate 8 MB pager buffer.
      scrollback_pager_history_size = 8;

      # Enable shell integration features for interactive shells.
      shell_integration = "enabled";
      # Notify when a command took ten seconds or more while focus is elsewhere.
      notify_on_cmd_finish = "unfocused 10";
    } // lib.optionalAttrs (terminalFont.size != null) {
      font_size = terminalFont.size;
    };

    actionAliases.kitty_scrollback_nvim = lib.mkIf enableKittyScrollback "kitten ${pkgs.vimPlugins.kitty-scrollback-nvim}/python/kitty_scrollback_nvim.py";

    keybindings = {
      "ctrl+t" = "new_tab_with_cwd";
      "ctrl+shift+t" = "send_key ctrl+t";
      "ctrl+shift+n" = "no_op";
      "ctrl+h" = "previous_tab";
      "ctrl+l" = "next_tab";
      "ctrl+g" =
        if enableKittyScrollback then
          "send_key ctrl+g"
        else
          "launch --title=scrollback --type=overlay --stdin-source=@screen_scrollback ${editor}";
    }
    // lib.optionalAttrs enableKittyScrollback {
      "ctrl+shift+g" = "kitty_scrollback_nvim";
      "ctrl+alt+g" = "kitty_scrollback_nvim --config ksb_builtin_last_cmd_output";
    };

    extraConfig = lib.mkAfter (
      ''
        symbol_map U+e738,U+e256,U+db82,U+df37,U+2615,U+279c,U+2718,U+21e1,U+2638,U+25ac ${symbolFont.family}
        symbol_map U+23FB-U+23FE,U+2665,U+26A1,U+2B58,U+E000-U+E00A,U+E0A0-U+E0A3,U+E0B0-U+E0D4,U+E200-U+E2A9,U+E300-U+E3E3,U+E5FA-U+E6AA,U+E700-U+E7C5,U+EA60-U+EBEB,U+F000-U+F2E0,U+F300-U+F32F,U+F400-U+F4A9,U+F500-U+F8FF,U+F0001-U+F1AF0 ${symbolFont.family}
      ''
      + lib.optionalString useNoctaliaTheme ''
        include ~/.config/kitty/themes/noctalia.conf
      ''
    );
  };
}
