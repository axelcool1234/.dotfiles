{
  hostVars,
  inputs,
  lib,
  myLib,
  pkgs,
  system,
  selfPkgs,
  ...
}:
let
  shellPackage = selfPkgs.${hostVars.shell};

  # A running desktop session keeps the PATH from the generation it started
  # with. Prefix this wrapper's packages so a fresh terminal opened after
  # `nh os switch` resolves the activated generation before that inherited
  # PATH.
  runtimePkgs = map (data: {
    inherit data;
    prefix = true;
  }) [
    # Utils
    selfPkgs.${hostVars.editor}  # Edit text within files
    pkgs.ripgrep     # Search text within files
    pkgs.fd          # Search files themselves
    pkgs.fzf         # Fuzzy finder
    selfPkgs.git     # Version control
    pkgs.gh          # GitHub CLI
    selfPkgs.jujutsu # Version control
    selfPkgs.jjui    # Jujutsu TUI
    selfPkgs.harness # Default LLM harness
    selfPkgs.pi      # Alternate LLM harness
    selfPkgs.helix   # Secondary editor
    selfPkgs.yazi    # Terminal file manager
    selfPkgs.zellij  # Alternative terminal and multiplexer
    selfPkgs.lean-highlighter # Highlight Lean snippets and files

    # Info
    selfPkgs.btop  # Machine health information
    pkgs.fastfetch # Machine specs

    # Nix
    inputs.nix-index-database.packages.${system}.nix-index-with-db # nix-locate
    inputs.nix-index-database.packages.${system}.comma-with-db     # ,
    pkgs.nh                                                        # (nh) replacement for nix os build/switch
    pkgs.nix-init                                                  # helper CLI for generating Nix package expressions from upstream source projects.
    pkgs.nix-output-monitor                                        # (nom) replacement for nix build
    pkgs.nix-tree                                                  # browse dependency graphs of nix derivations
    pkgs.nix-prefetch                                              # get hashes
  ];

  runtimePackages = [ shellPackage ] ++ map (entry: entry.data) runtimePkgs;

  collectRuntimePersist = key: myLib.collectPersistFromPackages key runtimePackages;
in
inputs.wrapper-modules.lib.wrapPackage {
  inherit pkgs;
  inherit runtimePkgs;

  package = shellPackage;

  env = {
    VISUAL = "${lib.getExe selfPkgs.${hostVars.editor}}"; # Default editor
    EDITOR = "${lib.getExe selfPkgs.${hostVars.editor}}"; # Default editor
  };

  passthru.persist = {
    systemDirectories = collectRuntimePersist "systemDirectories";
    systemFiles = collectRuntimePersist "systemFiles";

    homeDirectories = lib.unique (
      [
        # Keep this mount across shell changes so running Fish sessions can
        # finish using their history during activation.
        ".local/share/fish"
        ".local/share/zoxide" # zoxide's jump database
        ".elan" # Used for Lean toolchains
      ]
      ++ collectRuntimePersist "homeDirectories"
    );

    homeFiles = collectRuntimePersist "homeFiles";
  };
}
