{
  lib,
  pkgs,
  selfPkgs,
  ...
}:
let
  zellij = selfPkgs.zellij;
  launcher = pkgs.writeShellScriptBin "zellij-terminal" ''
    exec ${lib.getExe zellij} terminal "$@"
  '';
in
pkgs.symlinkJoin {
  name = "zellij-terminal";
  paths = [ launcher zellij ];

  # Preserve upstream's desktop actions and terminal argument declarations.
  postBuild = lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
    desktop=share/applications/dev.zellij.Zellij.desktop
    substitute "${zellij}/$desktop" "$out/zellij.desktop" \
      --replace-fail 'Exec=zellij terminal' "Exec=$out/bin/zellij-terminal" \
      --replace-fail 'TryExec=zellij' "TryExec=$out/bin/zellij-terminal"
    mv -f "$out/zellij.desktop" "$out/$desktop"
  '';

  meta = zellij.meta // { mainProgram = "zellij-terminal"; };
}
