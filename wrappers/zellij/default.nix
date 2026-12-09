{
  config,
  hostVars,
  inputs,
  lib,
  myLib,
  pkgs,
  selfPkgs,
  system,
  ...
}:
let
  shell = lib.getExe selfPkgs.${hostVars.shell};
  editor = lib.getExe selfPkgs.${hostVars.editor};
  zellij = import ./package.nix inputs.nushell-nixpkgs.legacyPackages.${system};
  terminalFont = hostVars.fonts.terminal;
  bundleTerminalFont =
    !hostVars.isNixosHost && pkgs.stdenv.hostPlatform.isLinux && terminalFont.packageAttrPath != null;
  scrollbackAction = pkgs.writeShellScript "zellij-scrollback" ''
    exec ${lib.getExe pkgs.python3} ${./scrollback.py} \
      ${lib.escapeShellArg (lib.getExe zellij)} ${lib.escapeShellArg "${selfPkgs.nushell}/nu-config/config.nu"}
  '';
  python = pkgs.python3.withPackages (ps: [
    ps.tree-sitter
    ps.tree-sitter-grammars.tree-sitter-kdl
  ]);
  settings = builtins.toJSON {
    font = {
      font = [ terminalFont.family ];
      font_features = terminalFont.features;
    }
    // lib.optionalAttrs (terminalFont.size != null) { font_size = [ terminalFont.size ]; };
    # The nvim executable receives Zellij's +<line> and renders its ANSI dump.
    scrollback_editor = if hostVars.editor == "neovim" then editor else null;
    scrollback_action = if hostVars.editor == "neovim" then scrollbackAction else null;
  };
  applyConfig = pkgs.writeShellScript "zellij-apply-config" ''
    exec ${lib.getExe python} ${./apply-config.py} ${lib.escapeShellArg settings} "$@"
  '';
in
{
  imports = [ ./module.nix ];

  config = {
    # The main nixpkgs pin predates the native terminal. Reuse the newer pin
    # already supplying Nushell so this trial doesn't need another input.
    package = zellij;

    # NixOS syncs these settings during user activation. A standalone launch
    # applies them before opening the native window.
    passthru.applyConfig = applyConfig;
    runShell = lib.optional (!hostVars.isNixosHost) ''
      if [[ "''${1:-}" == terminal && -z "''${ZELLIJ_CONFIG_FILE:-}''${ZELLIJ_CONFIG_DIR:-}" ]]; then
        ${applyConfig}
      fi
    '';

    # Zellij uses SHELL for new panes unless its config names another shell.
    # The system profile points to the environment wrapper with our CLI tools.
    # Refer to that path here because the environment wrapper includes Zellij.
    env.SHELL =
      if hostVars.isNixosHost then "/run/current-system/sw/bin/${baseNameOf shell}" else shell;

    # Standalone Linux launches need the font files as well as the family
    # name in config.kdl. Keep the system Fontconfig rules available too.
    constructFiles.fontconfig = lib.mkIf bundleTerminalFont {
      relPath = "etc/fonts/zellij-fonts.conf";
      content = myLib.fontconfigForPackages [ (lib.getAttrFromPath terminalFont.packageAttrPath pkgs) ];
    };
    envDefault.FONTCONFIG_FILE = lib.mkIf bundleTerminalFont config.constructFiles.fontconfig.path;

    # Use the configured editor for scrollback when launched outside our shell.
    envDefault.EDITOR = editor;
  };
}
