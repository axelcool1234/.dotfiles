# Parse the saved line into tokens with Nushell's own syntax shapes. A token's
# spelling and shape tell us which literal paths and commands we can check.
def valid-history-line [line: string]: nothing -> bool {
  ast $line --flatten | all {|part|
    let path = $part.content | str replace --regex r#'^(["`\x27])(.*)\1$'# '$2'
    let explicit = $path =~ '^(?:/|\./|\.\./|~/)'

    # Leave patterned and escaped arguments to the shell at execution time.
    if $path =~ '[*?\[\]\\]' or $path == '-' {
      true
    } else if $part.shape == 'shape_directory' {
      try { ($path | path expand --strict | path type) == 'dir' } catch { false }
    } else if $explicit or $part.shape in [shape_filepath shape_globpattern] {
      $path | path exists
    } else if $part.shape == 'shape_external' {
      which $path | is-not-empty
    } else {
      true
    }
  }
}

def history-hint [context: record]: nothing -> any {
  let history = $nu.history-path
  if ($history | is-empty) or not ($history | path exists) { return null }

  let db = open $history
  # BINARY compares bytes. The byte FF sorts after any continuation of a valid
  # UTF-8 prefix, including a prefix containing SQLite pattern characters.
  let bounds = "command_line > :prefix AND command_line < CAST(:prefix || X'FF' AS TEXT)"
  let window = 256
  let limit = 24
  let params = { cwd: $context.cwd, prefix: $context.line }

  # Prefer the current directory even when its matching command is older.
  for local in [true false] {
    let filter = if $local { 'cwd = :cwd' } else { 'cwd IS NOT :cwd' }
    let recentWhere = if $local { 'WHERE cwd = :cwd' } else { "" }
    let recent = $"\(SELECT id, command_line, cwd FROM history ($recentWhere) ORDER BY id DESC LIMIT ($window))"

    # Check recent rows before seeking older matches in Reedline's command_line
    # index. The cwd index keeps the recent window cheap even in a new directory.
    for source in [$recent 'history INDEXED BY idx_history_cmd'] {
      if $local and $source != $recent {
        # The local window covered a small directory's entire history. Check
        # for an older row before scanning a common prefix from other directories.
        let older = $db | query db $"
          SELECT EXISTS\(SELECT 1 FROM history WHERE cwd = :cwd LIMIT 1 OFFSET ($window)) AS found
        " --params { cwd: $context.cwd } | get 0.found
        if $older == 0 { break }
      }

      let matches = $db | query db $"
        SELECT command_line FROM ($source)
        WHERE ($filter) AND ($bounds)
        ORDER BY id DESC LIMIT ($limit)
      " --params $params
      # The first valid candidate in this pass is the most recent one. When
      # the recent window hit the limit, it already covered all 24 candidates.
      for candidate in ($matches | get command_line | uniq) {
        if (try { valid-history-line $candidate } catch { false }) {
          return ($candidate | str substring --utf-8-bytes ($context.pos)..)
        }
      }
      if ($matches | length) == $limit { break }
    }
  }
}

# Reedline appends the hint after the caret. Accept candidates whose span ends
# there and whose value extends the typed text. Nu reports spans in UTF-8 bytes.
def completion-suffix [line: string, matches: list]: nothing -> any {
  let end = $line | str length --utf-8-bytes
  for candidate in $matches {
    if $candidate.span.end? != $end { continue }
    let typed = $line | str substring --utf-8-bytes ($candidate.span.start)..
    if $candidate.value != $typed and ($candidate.value | str starts-with $typed) {
      return ($candidate.value | str substring --utf-8-bytes ($typed | str length --utf-8-bytes)..)
    }
  }
}

def completion-hint [line: string]: nothing -> any {
  # Wait for a prefix before suggesting a completions-based argument. History
  # can still fill in the rest of a command after a space.
  if $line =~ '\s$' { return null }

  # Nushell exposes the active token and argument position even inside a pipe.
  # Use that context to select the relevant completion source.
  let input = $line | commandline complete --input
  let token = $input.token.text
  let place = $input.place
  if ($token | is-empty) { return null }

  if $place.kind? == 'flag-name' {
    # Ask for the active command's flags with the Carapace fallback suspended.
    let flags = with-env { DOTFILES_NU_AUTOSUGGESTING: '1' } {
      $line | commandline complete --detailed | where kind == 'flag'
    }
    return (completion-suffix $line $flags)
  }

  # Use the built-in command and path sources during repaint. A partial first
  # argument can extend the recognized command name into a subcommand.
  let command = match $place.kind? {
    'command' => $token,
    'positional' if $place.index? == 0 => $"($place.command.0) ($token)",
    _ => null
  }
  if $command != null {
    let hint = completion-suffix $command ($command | commandline complete --type command --detailed)
    if $hint != null { return $hint }
  }

  # Directory-typed positions such as cd get directory-only suggestions.
  let type = if $place.shape? == 'directory' { 'directory' } else { 'path' }
  completion-suffix $token ($token | commandline complete --type $type --detailed)
}

export def autosuggest [context: record]: nothing -> any {
  # Append hints at the end of the line. Nushell treats a leading space as
  # private by default, so leave those drafts clear too.
  if ($context.line | is-empty) or $context.line =~ '^\s' or $context.pos != ($context.line | str length --utf-8-bytes) {
    return null
  }

  # A missing or unavailable history database can fall through to completions.
  let hint = try { history-hint $context }
  if $hint != null { return $hint }
  try { completion-hint $context.line }
}
