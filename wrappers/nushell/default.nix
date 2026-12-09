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

    # These programs need to be on PATH when running the standalone wrapper too.
    runtimePkgs = [
      pkgs.direnv
      pkgs.fzf
      pkgs.zoxide
      selfPkgs.jjui
    ];

    "config.nu".content = ''
      # Nix assembles this as config.nu. Nushell loads the generated externs
      # first, then runs this section, then loads the usual autoload files.
      use ${./hinter.nu} [autosuggest cycle-autosuggestion autosuggestion-menu record-history-paths]
      use ${./nix-completions.nu} complete-local-flake
      use std/clip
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

      $env.PROMPT_COMMAND_RIGHT = {||
        # $ans describes the user's last command, even when a pre-prompt hook
        # has run since. Job counts come straight from the current Nu session.
        let code = $ans.exit_code? | default 0
        let duration = $ans.duration? | default 0sec
        let jobs = job list | length
        let color = config use-colors
        [
          (if $code != 0 {
            if $color { $"(ansi red)exit ($code)(ansi reset)" } else { $"exit ($code)" }
          })
          (if $duration > 2sec {
            let elapsed = $duration | format duration sec
            if $color { $"(ansi magenta)($elapsed)(ansi reset)" } else { $elapsed }
          })
          (if $jobs > 0 {
            if $color { $"(ansi cyan)jobs ($jobs)(ansi reset)" } else { $"jobs ($jobs)" }
          })
        ] | compact | str join '  '
      }

      $env.config.show_banner = false
      # Keep the shell prompt in a single editing mode.
      $env.config.edit_mode = 'emacs'
      $env.config.hooks.command_not_found = (source ${nixIndex}/etc/profile.d/command-not-found.nu)

      # SQLite stores the directory alongside each command. The custom hinter
      # ranks this history and uses completion candidates when history runs out.
      $env.config.history.file_format = 'sqlite'
      $env.config.hinter.closure = {|context| autosuggest $context }

      $env.config.completions.persistent_menus = true

      # Give Tab the built-in IDE menu's descriptions while preserving its
      # default theme colors and keeping the same completion providers.
      let tab_menu = $env.config.menus
        | where name == 'ide_completion_menu'
        | first
        | update name 'completion_menu'
        | update type.border false
        | update type.correct_cursor_pos true
      $env.config.menus = ($env.config.menus | where name != 'completion_menu' | append $tab_menu)

      # F4 shows the same candidates as Ctrl+N/P. Reedline calls the source
      # only for the open menu, so typing with the menu closed still uses the
      # single-suggestion hinter above.
      $env.config.menus ++= [{
        name: autosuggestion_menu
        # Nu treats ! followed by digits as a selection marker in the text
        # handed to a menu. In diff mode the source gets the live draft, so a
        # literal ! in the command cannot shift the insertion span.
        input_mode: diff
        marker: '| '
        type: {layout: columnar columns: 1}
        style: {text: green selected_text: {attr: r}}
        source: {|buffer| autosuggestion-menu $buffer }
      }]

      # Host commands also pass through pre_execution. Cycling and copying
      # leave the draft in place, so preserve its hint selection for both.
      $env.config.hooks.pre_execution ++= [{||
        let line = commandline
        if $line != 'copy-command-line' and not ($line | str starts-with 'cycle-autosuggestion ') {
          hide-env --ignore-errors DOTFILES_NU_HINT_CYCLE DOTFILES_NU_HISTORY_CYCLE
          record-history-paths $line
        }
      }]

      # Tab can call Carapace for external completions. The hinter sets a scoped
      # marker when checking flags to keep Carapace off the repaint path.
      $env.config.completions.external.completer = {|token, place|
        if $env.DOTFILES_NU_AUTOSUGGESTING? == '1' or ($place.command | is-empty) { return null }

        # A generated extern can report its whole command name in the first
        # slot, such as "git switch" or "nix build". CLI completers need each
        # word as its own argument. For a raw external call, the first slot
        # already names the executable, which can itself contain spaces.
        let head = $place.command.0
        let words = if $place.kind? != 'external-arg' and ($head | str contains ' ') {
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

      # Check on each prompt so changes to watched files reload even without
      # a directory change. Nulls in the direnv diff remove variables.
      $env.config.hooks.pre_prompt ++= [{||
        # Ctrl+C starts a fresh prompt without running pre_execution. The
        # cycle binding keeps the draft, so only clear state at an empty line.
        if ($env.DOTFILES_NU_HINT_CYCLE? != null or $env.DOTFILES_NU_HISTORY_CYCLE? != null) and (commandline | is-empty) {
          hide-env --ignore-errors DOTFILES_NU_HINT_CYCLE DOTFILES_NU_HISTORY_CYCLE
        }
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

      ${lib.optionalString (hostVars.editor == "neovim") ''
        if ($env.ZELLIJ_SESSION_NAME? != null and $env.ZELLIJ_PANE_ID? != null) {
          $env.config.keybindings ++= [{
            name: zellij_scrollback_edit_command
            # Zellij's scrollback action sends this event to the prompt after
            # checking that this wrapped Nushell owns the focused pane.
            modifier: control_alt_shift
            keycode: f12
            mode: [emacs vi_insert vi_normal vi_visual helix_insert helix_normal helix_select]
            event: {send: executehostcommand, cmd: 'zellij-scrollback-edit-command'}
          }]
        }

        def zellij-scrollback-edit-command [] {
          # Nushell owns the live draft. Save it separately from Zellij's
          # terminal display, which may wrap it or include prompt decorations.
          let draft = commandline
          let cursor = commandline get-cursor
          let offset = $draft | str substring --grapheme-clusters 0..<$cursor | str length --utf-8-bytes
          let directory = mktemp --directory --tmpdir nu-zellij-edit.XXXXXX
          let command_file = $directory | path join command.nu
          let history_file = $directory | path join scrollback.dump
          let zellij = '${lib.getExe (import ../zellij/package.nix inputs.nushell-nixpkgs.legacyPackages.${system})}'
          let editor = $env.EDITOR? | default 'nvim'

          let edited = try {
            $draft | save --raw $command_file
            ^$zellij --session $env.ZELLIJ_SESSION_NAME action dump-screen --full --ansi --pane-id $env.ZELLIJ_PANE_ID --path $history_file
            with-env {
              DOTFILES_ZELLIJ_COMMAND_SCROLLBACK: $history_file
              DOTFILES_ZELLIJ_COMMAND_OFFSET: ($offset | into string)
            } {
              ^$editor $command_file
            }
            open --raw $command_file
          } catch {|error|
            rm --recursive --force $directory
            error make $error.raw
          }
          rm --recursive --force $directory

          # Return a saved edit to the prompt. Enter still belongs to the user.
          if $edited != $draft { commandline edit --replace $edited }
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

      def copy-command-line [] {
        let draft = commandline
        if ($draft | str trim | is-empty) { return }

        # Use Nu's default highlighting so shared snippets don't depend on
        # the active terminal theme. The OSC 52 payload retains the colors.
        $env.config.color_config = {}
        let highlighted = $draft | nu-highlight | ansi opt --compat

        # A longer fence lets pasted Markdown inside the draft stay literal.
        let backtick_runs = $draft | parse --regex '(?<run>`+)' | get run | str length
        let fence_width = ([2] | append $backtick_runs | math max) + 1
        let fence = "" | fill --width $fence_width --character '`'
        [$"($fence)ansi" $highlighted $fence] | str join (char newline) | clip copy52 --ansi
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
          name: copy_command_line
          modifier: control_alt
          keycode: char_c
          mode: [emacs vi_insert vi_normal vi_visual helix_insert helix_normal helix_select]
          event: {send: executehostcommand, cmd: 'copy-command-line'}
        }
        {
          name: show_autosuggestions
          modifier: none
          keycode: f4
          mode: [emacs vi_insert vi_normal vi_visual helix_insert]
          # Ghost hints append to the draft. Start at its end so a match
          # cannot splice a second copy of text already after the caret.
          event: [{send: toend} {send: menu, name: autosuggestion_menu}]
        }
        {
          name: show_autosuggestions_helix
          modifier: none
          keycode: f4
          mode: [helix_normal helix_select]
          # While completing, letters refine the draft instead of moving the
          # caret inside the text that the menu is about to complete.
          event: [{send: switchmode, mode: helix_insert} {send: toend} {send: menu, name: autosuggestion_menu}]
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
          event: {until: [{send: menuright} {send: historyhintwordcomplete} {edit: movewordright}]}
        }
        # Menus provide suggestions for the text up to the cursor. Keep the
        # word-movement keys from moving into that text while a menu is open.
        {
          name: move_word_left
          modifier: control
          keycode: left
          mode: [emacs vi_insert helix_insert helix_normal helix_select]
          event: {until: [{send: menuleft} {edit: movewordleft}]}
        }
        {
          name: move_word_right
          modifier: control
          keycode: right
          mode: [emacs vi_insert helix_insert helix_normal helix_select]
          event: {until: [{send: menuright} {send: historyhintwordcomplete} {edit: movewordright}]}
        }
        {
          name: select_word_left
          modifier: control_shift
          keycode: left
          mode: [emacs vi_insert helix_insert helix_normal helix_select]
          event: {until: [{send: menuleft} {edit: movewordleft, select: true}]}
        }
        {
          name: select_word_right
          modifier: control_shift
          keycode: right
          mode: [emacs vi_insert helix_insert helix_normal helix_select]
          event: {until: [{send: menuright} {edit: movewordright, select: true}]}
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
    ];
  };
}
