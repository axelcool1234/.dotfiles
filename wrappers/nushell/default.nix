{
  inputs,
  lib,
  pkgs,
  selfPkgs,
  system,
  ...
}:
let
  # The vendor autoload file from zoxide's package supplies Tab completions.
  # This generated init script supplies the z and zi commands and tracking hook.
  zoxideInit = pkgs.runCommand "zoxide-init.nu" { } ''
    ${lib.getExe pkgs.zoxide} init nushell > "$out"
  '';
in
{
  imports = [ ./module.nix ];

  config = {
    # Use the same Nushell version to generate, parse, and load the completions.
    package = inputs.nushell-nixpkgs.legacyPackages.${system}.nushell;

    # Curate the tools used in this setup. Cargo's completion spec is available
    # without pulling a Rust toolchain into the build.
    completionPackages = {
      cargo = null;
      fd = pkgs.fd;
      fzf = pkgs.fzf;
      git = pkgs.git;
      jj = pkgs.jujutsu;
      nh = pkgs.nh;
      nix = pkgs.nix;
      rg = pkgs.ripgrep;
      yazi = pkgs.yazi;
      zoxide = pkgs.zoxide;
    };

    # These programs need to be on PATH when running the standalone wrapper too.
    runtimePkgs = [
      pkgs.direnv
      pkgs.fzf
      pkgs.lorri
      pkgs.zoxide
      selfPkgs.jjui
    ];

    "config.nu".content = ''
      # Nix assembles this as config.nu. Nushell loads the generated externs
      # first, then runs this section, then loads the usual autoload files.
      use ${./hinter.nu} autosuggest
      source ${zoxideInit}

      # Resolve the login name and short hostname once. The prompt closure runs
      # for each prompt, so it only recomputes the working directory.
      let username = ^${lib.getExe' pkgs.coreutils "id"} -un | str trim
      let hostname = sys host | get hostname | split row '.' | first
      $env.PROMPT_COMMAND = {||
        # A path relative to home is displayed with ~. Paths outside home
        # keep their absolute spelling, including any spaces.
        let directory = match (try { $env.PWD | path relative-to $nu.home-dir }) {
          null => $env.PWD,
          "" => '~',
          $relative => (['~' $relative] | path join)
        }
        # Match Fish's bright green user and green directory. Reset the style
        # for the host so it uses the terminal's foreground color.
        if (config use-colors) {
          $"(ansi light_green)($username)(ansi reset)@($hostname) (ansi green)($directory)(ansi reset)"
        } else {
          $"($username)@($hostname) ($directory)"
        }
      }
      $env.PROMPT_INDICATOR = {||
        # Reedline colors the indicator separately from the prompt body.
        if (config use-colors) { $"(ansi reset)> " } else { "> " }
      }
      $env.PROMPT_COMMAND_RIGHT = ""

      $env.config.show_banner = false

      # SQLite stores the directory alongside each command. The custom hinter
      # ranks this history and uses completion candidates when history runs out.
      $env.config.history.file_format = 'sqlite'
      $env.config.hinter.closure = {|context| autosuggest $context }

      # Tab can call Carapace for external completions. The hinter sets a scoped
      # marker when checking flags to keep Carapace off the repaint path.
      # place.command contains the words of the active command, even in a pipe.
      $env.config.completions.external.completer = {|place|
        if $env.DOTFILES_NU_AUTOSUGGESTING? == '1' or ($place.command | is-empty) { return null }
        try {
          ^${lib.getExe pkgs.carapace} $place.command.0 nushell ...$place.command | from json
        }
      }

      # Check on each prompt so a background lorri build can update a shell
      # that stays in the same directory. Nulls in the diff remove variables.
      $env.config.hooks.pre_prompt ++= [{||
        let changes = try { ^${lib.getExe pkgs.direnv} export json | from json } | default {}
        let removed = $changes | transpose name value | where value == null | get name
        hide-env --ignore-errors ...$removed
        $changes | reject ...$removed | load-env
      }]

      # Yazi writes its last directory to a temporary file. --env lets cd
      # change the caller's directory, and --wrapped forwards Yazi's options.
      def --env --wrapped y [...args: string] {
        let file = mktemp --tmpdir yazi-cwd.XXXXXX
        try {
          ^${lib.getExe selfPkgs.yazi} ...$args --cwd-file $file
          let cwd = open --raw $file
          if ($cwd | is-not-empty) and $cwd != $env.PWD { cd $cwd }
        } catch {|error|
          rm --force $file
          error make {msg: $error.msg}
        }
        rm --force $file
      }

      # Carry over Ctrl+J for jjui and the Fish direction of Ctrl+N / Ctrl+P.
      # Reedline searches by prefix when the caret is at the end of the draft.
      $env.config.keybindings ++= [
        {
          name: jjui
          modifier: control
          keycode: char_j
          mode: [emacs vi_insert vi_normal]
          event: {send: executehostcommand, cmd: 'jjui'}
        }
        {
          name: history_back
          modifier: control
          keycode: char_n
          mode: [emacs vi_insert]
          event: {send: previoushistory}
        }
        {
          name: history_forward
          modifier: control
          keycode: char_p
          mode: [emacs vi_insert]
          event: {send: nexthistory}
        }
      ]
    '';

    passthru.persist.homeDirectories = [
      ".config/nushell" # SQLite history and its companion files
      ".local/share/direnv" # Per-project allow and deny decisions
      ".cache/lorri" # Cached development environments and their GC roots
    ];
  };
}
