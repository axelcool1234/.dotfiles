{
  selfPkgs,
  baseVars,
  lib,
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

  # Keep the passwd entry on the stable system-profile path and register it in
  # /etc/shells. In addition to normal login-shell checks, pkexec rejects a
  # session whose SHELL is not listed there.
  users.users.${baseVars.username}.shell = profileShell;
}
