{
  completionPackages,
  completionSources,
  lib,
  nushell,
  pkgs,
}:
let
  # Build a small profile for the completion generator to search. Its inputs
  # come from completionPackages, so the result follows the pinned tools.
  sources = pkgs.buildEnv {
    name = "nushell-completion-sources";
    paths = lib.unique (lib.filter (pkg: pkg != null) (lib.attrValues completionPackages));
    # Some packages keep their manual pages in a separate output.
    extraOutputsToInstall = [ "man" ];
    pathsToLink = [
      "/bin"
      "/share/fish/vendor_completions.d"
      "/share/zsh/site-functions"
      "/share/man"
      "/share/nushell/vendor/autoload"
    ];
    ignoreCollisions = true;
  };
in
pkgs.runCommand "nushell-completions"
  {
    # The generator invokes these tools in the build sandbox to inspect their
    # completion formats. The interactive shell uses the generated Nu source.
    nativeBuildInputs = [
      pkgs.carapace
      pkgs.fish
      pkgs.mandoc
      pkgs.zsh
    ];
    # Pass structured input to the builder. Spec-only commands can skip the
    # --help fallback because there is no executable in their source profile.
    completionCommands = builtins.toJSON (
      lib.mapAttrsToList (name: package: {
        inherit name;
        hasExecutable = package != null;
        sources = completionSources.${name} or null;
      }) completionPackages
    );
    MANPATH = "${sources}/share/man";
    FPATH = "${sources}/share/zsh/site-functions:${pkgs.zsh}/share/zsh/${pkgs.zsh.version}/functions";
  }
  ''
    # Keep provider caches and configuration inside the build's scratch space.
    export HOME="$TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
    export XDG_DATA_HOME="$HOME/.local/share" XDG_DATA_DIRS=${sources}/share
    export PATH="$PATH:${sources}/bin"

    # Point each native completion at its original store file. This keeps the
    # runtime output independent of the combined build-time profile.
    autoload="$out/share/nushell/vendor/autoload"
    mkdir -p "$HOME" "$autoload"
    for file in ${sources}/share/nushell/vendor/autoload/*.nu; do
      if [[ -f "$file" ]]; then
        ln -s "$(realpath "$file")" "$autoload/''${file##*/}"
      fi
    done

    # The script starts a bounded subprocess per completion source and checks
    # that the assembled source parses before publishing it to the store.
    ${lib.getExe nushell} --no-config-file ${./generate-completions.nu} ${lib.getExe nushell}
  ''
