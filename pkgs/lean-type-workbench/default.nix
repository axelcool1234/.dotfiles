{
  lib,
  pkgs,
  ...
}:

pkgs.writeShellApplication {
  name = "lean-type-workbench";

  runtimeInputs = [
    pkgs.coreutils
    pkgs.elan
  ];

  text = ''
    export LEAN_WORKBENCH_ASSETS=${./.}
    export LEAN_WORKBENCH_BIN=${pkgs.lean4}/bin
    exec ${pkgs.lean4}/bin/lean --run ${./Server.lean} "$@"
  '';

  meta = {
    description = "Explore Lean term application and evaluation in a local browser";
    mainProgram = "lean-type-workbench";
    platforms = lib.platforms.unix;
  };
}
