{
  hostVars,
  inputs,
  lib,
  pkgs,
  selfPkgs,
  system,
  ...
}:
let
  enableKittyScrollbackCommandEdit = hostVars.terminal == "kitty" && hostVars.editor == "neovim";
  kittyScrollbackKitten = "${pkgs.vimPlugins.kitty-scrollback-nvim}/python/kitty_scrollback_nvim.py";
  nixIndex = inputs.nix-index-database.packages.${system}.nix-index-with-db;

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
      gh = pkgs.gh;
      git = pkgs.git;
      jj = pkgs.jujutsu;
      lorri = pkgs.lorri;
      nh = pkgs.nh;
      niri = pkgs.niri;
      nix = pkgs.nix;
      nix-init = pkgs.nix-init;
      nix-locate = pkgs.nix-index;
      nix-tree = pkgs.nix-tree;
      nom = pkgs.nix-output-monitor;
      rg = pkgs.ripgrep;
      yazi = pkgs.yazi;
      zoxide = pkgs.zoxide;
    };

    # Lorri's man page lists the top-level flags. Help supplies the subcommands.
    completionSources.lorri = [
      "help"
      "man"
    ];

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
      use ${./hinter.nu} [autosuggest cycle-autosuggestion]
      use ${./nix-completions.nu} complete-local-flake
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
        # Match Fish's bright green user and green directory. Named ANSI colors
        # follow Kitty's live palette, and reset uses its default foreground.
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
      # Nushell 0.117 shares the Vi prompt indicators with Helix mode.
      $env.PROMPT_INDICATOR_VI_INSERT = $env.PROMPT_INDICATOR
      $env.PROMPT_INDICATOR_VI_NORMAL = $env.PROMPT_INDICATOR
      $env.PROMPT_COMMAND_RIGHT = ""

      $env.config.show_banner = false
      $env.config.edit_mode = 'helix'
      $env.config.hooks.command_not_found = (source ${nixIndex}/etc/profile.d/command-not-found.nu)

      # SQLite stores the directory alongside each command. The custom hinter
      # ranks this history and uses completion candidates when history runs out.
      $env.config.history.file_format = 'sqlite'
      $env.config.hinter.closure = {|context| autosuggest $context }

      $env.config.completions.persistent_menus = true

      # Host commands also pass through pre_execution. Keep the selection for
      # the cycle binding and clear it when a different command runs.
      $env.config.hooks.pre_execution ++= [{||
        if not ((commandline) | str starts-with 'cycle-autosuggestion ') {
          hide-env --ignore-errors DOTFILES_NU_HINT_CYCLE DOTFILES_NU_HISTORY_CYCLE
        }
      }]

      # Tab can call Carapace for external completions. The hinter sets a scoped
      # marker when checking flags to keep Carapace off the repaint path.
      $env.config.completions.external.completer = {|token, place|
        if $env.DOTFILES_NU_AUTOSUGGESTING? == '1' or ($place.command | is-empty) { return null }

        # A generated extern can report its whole command name in the first
        # slot, such as "nix build". Expand that slot for Nix's CLI completers.
        let head = $place.command.0
        let words = if $head =~ '^(nix|nom|nh) ' {
          ($head | split row ' ') | append ($place.command | skip 1)
        } else { $place.command }
        if $words.0 in [nix nom nh] {
          let candidates = try {
            complete-local-flake $token $words ${lib.getExe pkgs.nix} ${lib.getExe' pkgs.coreutils "timeout"}
          }
          if $candidates != null { return $candidates }
        }

        # The nom subcommands forward these arguments directly to Nix.
        let args = if $words.0 == 'nom' and $words.1? in [build shell develop] {
          [nix] | append ($words | skip 1)
        } else { $words }
        try {
          ^${lib.getExe pkgs.carapace} $args.0 nushell ...$args | from json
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

      ${lib.optionalString enableKittyScrollbackCommandEdit ''
        if ($env.KITTY_WINDOW_ID? | is-not-empty) {
          $env.config.keybindings ++= [{
            name: kitty_scrollback_edit_command
            modifier: control
            keycode: char_g
            mode: [emacs vi_insert vi_normal vi_visual helix_insert helix_normal helix_select]
            event: {send: executehostcommand, cmd: 'kitty-scrollback-edit-command'}
          }]
        }

        def kitty-scrollback-edit-command [] {
          # Carry the draft as one literal argument, including newlines and
          # shell syntax. Clear the prompt only after Kitty accepts the launch.
          let draft = commandline | encode base64
          (^${lib.getExe' pkgs.kitty "kitten"} @ kitten
            --match $"id:($env.KITTY_WINDOW_ID)" ${kittyScrollbackKitten}
            --env 'KITTY_SCROLLBACK_NVIM_MODE=command_line_editing'
            --env $"KITTY_SCROLLBACK_NVIM_EDIT_DRAFT=($draft)")
          commandline edit --replace ""
        }
      ''}

      def resume-frozen-job [] {
        try { job unfreeze } catch {|err|
          if $err.details.code != 'nu::shell::job::none_to_unfreeze' {
            error make $err.raw
          }

          # Nushell forgets the last frozen job ID when that job finishes.
          # If there are older frozen jobs, resume the newest one still listed.
          let id = job list | where type == 'frozen' | sort-by id --reverse | get -o 0.id
          if $id != null { job unfreeze $id }
        }
      }

      # Ctrl+N / Ctrl+P move through menu items first, then through inline
      # hints for a draft or through history from an empty prompt.
      $env.config.keybindings ++= [
        {
          name: resume_frozen_job
          modifier: control
          keycode: char_z
          mode: [emacs vi_insert vi_normal vi_visual helix_insert helix_normal helix_select]
          event: {until: [
            {send: menupageprevious}
            {send: executehostcommand, cmd: 'resume-frozen-job'}
          ]}
        }
        {
          name: jjui
          modifier: control
          keycode: char_j
          mode: [emacs vi_insert vi_normal helix_insert helix_normal]
          event: {send: executehostcommand, cmd: 'jjui'}
        }
        {
          name: accept_suggestion
          modifier: control
          keycode: char_f
          mode: [emacs vi_insert vi_normal vi_visual helix_insert helix_normal helix_select]
          event: {until: [{send: menuaccept} {send: historyhintcomplete} {send: right}]}
        }
        {
          name: accept_suggestion_word
          modifier: alt
          keycode: char_f
          mode: [emacs vi_insert vi_normal vi_visual helix_insert helix_normal helix_select]
          event: {until: [{send: historyhintwordcomplete} {edit: movewordright}]}
        }
        {
          name: next_suggestion
          modifier: control
          keycode: char_n
          mode: [emacs vi_insert helix_insert helix_normal helix_select]
          event: {until: [{send: menunext} {send: executehostcommand, cmd: 'cycle-autosuggestion 1'}]}
        }
        {
          name: previous_suggestion
          modifier: control
          keycode: char_p
          mode: [emacs vi_insert helix_insert helix_normal helix_select]
          event: {until: [{send: menuprevious} {send: executehostcommand, cmd: 'cycle-autosuggestion -1'}]}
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
