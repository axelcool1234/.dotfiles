{
  description = "Flake Config";

  # Flake inputs are the external dependencies this repository can import.
  # Each input becomes available later under `inputs.<name>`.
  inputs = {
    # Main nixpkgs source used for packages and NixOS systems.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Nushell 0.117 adds generate completions. This input upgrades just Nushell
    # while the main nixpkgs pin continues to supply the rest of the system.
    # Once this version is available on nixpkgs we can remove it.
    nushell-nixpkgs.url = "github:NixOS/nixpkgs/c555305170f8bdcc9d420912c04cdf3d6d61d08c";

    # Hardware-specific NixOS modules from the NixOS hardware project.
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";

    # Declarative disk partitioning and formatting.
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Opt-in persistence helpers for ephemeral roots.
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # NixOS in Windows Subsystem for Linux.
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Package wrapping library.
    wrapper-modules.url = "github:BirdeeHub/nix-wrapper-modules";

    # Browser input for the configured default browser implementation.
    glide = {
      url = "github:glide-browser/glide.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Spotify theming/configuration helper.
    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Package index helpers used by the shell environment.
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Discord/Vesktop configuration module source.
    nixcord.url = "github:FlameFlag/nixcord";

    # Declarative home file manager for files we want linked into the user's home.
    hjem = {
      url = "github:feel-co/hjem";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Custom Helix fork.
    modded-helix = {
      url = "github:axelcool1234/helix/modded";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # External package source for the LLM harness alias.
    llm-agents.url = "github:numtide/llm-agents.nix";

    # Noctalia v5 shell.
    noctalia = {
      url = "github:noctalia-dev/noctalia";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Native Wayland file manager.
    luciole = {
      url = "github:noctalia-dev/luciole";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Pin the external app templates used by the Noctalia wrapper so theme
    # behavior does not depend on a mutable runtime catalog download.
    noctalia-templates = {
      url = "github:noctalia-dev/community-templates";
      flake = false;
    };

    # The following are git issues that my dotfiles guard on in some form.

    # Refresh with `nix flake update lean-repeat-issue`. Neovim evaluation
    # asserts this issue is still open before keeping its infoview workaround.
    lean-repeat-issue = {
      url = "file+https://api.github.com/repos/leanprover/lean4/issues/14704";
      flake = false;
    };

    # Refresh with `nix flake update lean-rpc-cancellation-issue`. Review the
    # local infoview request cancellation when upstream closes #492.
    lean-rpc-cancellation-issue = {
      url = "file+https://api.github.com/repos/Julian/lean.nvim/issues/492";
      flake = false;
    };
  };

  # `outputs` is the function that turns all flake inputs into the values this
  # flake exports: packages, NixOS configurations, and so on.
  outputs =

    # Pattern-match the argument attrset passed by the flake system.
    #
    # `inputs` is the full attrset of all inputs, including `self`.
    # `self` is also pulled out separately because we use it often.
    # `...` means there may be additional attributes in the input attrset and we
    # do not need to name them all explicitly.
    { self, ... }@inputs:
    let
      # Shared nixpkgs helper library.
      lib = inputs.nixpkgs.lib;

      # Evaluate the typed defaults module once and reuse both package aliases
      # and font metadata across the flake.
      evaluatedDefaults = lib.evalModules {
        modules = [ ./defaults.nix ];
      };

      defaults = evaluatedDefaults.config.preferences.defaults;
      aliases = defaults.aliases;

      # Project-local helper functions from `./lib/default.nix`.
      myLib = import ./lib {
        inherit lib self inputs aliases;
      };

      # Common argument attrset passed into every file under `outputs/`.
      # This avoids repeating `inherit self inputs lib myLib;` for each one.
      args = {
        inherit self inputs lib myLib defaults;
      };

      # Discover every exported output module entrypoint under `outputs/`.
      # This collects:
      # - `name.nix`
      # - `name/default.nix`
      #
      # It does not recurse into nested helper trees. To nest outputs, add a
      # boundary directory with its own `default.nix` entrypoint.
      # Example shape:
      # {
      #   bundles = ./outputs/bundles.nix;
      #   features = ./outputs/features.nix;
      #   packages = ./outputs/packages.nix;
      #   ...
      # }
      outputFiles = myLib.importTree.entries ./outputs;

      # Import each output file with the shared `args` attrset.
      #
      # Input to the lambda:
      # - `_name`: output name, like `packages`
      # - `file`: path to the corresponding file in `outputs/`
      #
      # Output from the lambda:
      # - the value exported by that file, such as the packages attrset or the
      #   nixosConfigurations attrset
      #
      # Output from the whole `mapAttrs` call:
      # {
      #   bundles = <attrset>;
      #   features = <attrset>;
      #   hosts = <attrset>;
      #   ...
      # }
      generatedOutputs = lib.mapAttrs (_name: file: import file args) outputFiles;
    in

    # Final flake outputs.
    generatedOutputs;
}
