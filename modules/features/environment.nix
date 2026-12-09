{
  selfPkgs,
  baseVars,
  hostVars,
  lib,
  pkgs,
  ...
}:
let
  # Derive the profile path from the wrapper's executable name. For the
  # nushell package, that executable is nu.
  profileShell = "/run/current-system/sw/bin/${baseNameOf (lib.getExe selfPkgs.environment)}";
in
{
  environment.shells = [ profileShell ];

  # Installing the environment wrapper puts its executable in the profile and
  # brings in the editor and CLI tools through the wrapper's PATH.
  environment.systemPackages = [
    selfPkgs.environment
  ];

  # Zellij's desktop launcher and CLI share a writable config.kdl. Sync the
  # terminal font and colored scrollback there for both launch paths.
  system.userActivationScripts.zellijConfig = lib.mkIf (hostVars.compositor != null) {
    text = ''
      if [ "$(${lib.getExe' pkgs.coreutils "id"} -un)" = ${lib.escapeShellArg baseVars.username} ]; then
        ${selfPkgs.zellij.applyConfig}
      fi
    '';
  };

  # Keep the passwd entry on the stable system-profile path and register it in
  # /etc/shells. In addition to normal login-shell checks, pkexec rejects a
  # session whose SHELL is not listed there.
  users.users.${baseVars.username}.shell = profileShell;
}
