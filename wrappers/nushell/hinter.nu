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

def history-hints [context: record, count: int]: nothing -> list<string> {
  let history = $nu.history-path
  if not $nu.history-enabled or ($history | is-empty) or not ($history | path exists) { return [] }

  let db = open $history
  mut hints = []
  # BINARY compares bytes. The byte FF sorts after any continuation of a valid
  # UTF-8 prefix, including a prefix containing SQLite pattern characters.
  let bounds = "command_line > :prefix AND command_line < CAST(:prefix || X'FF' AS TEXT)"
  let window = 256
  let limit = 24
  let params = { cwd: $context.cwd, prefix: $context.line }
  # Deduplicate before the limit when cycling so repeated commands don't
  # fill the candidate window. Keep the regular repaint query as it was.
  let group = if $count > 1 { 'GROUP BY command_line' } else { '' }
  let rank = if $count > 1 { 'MAX(id)' } else { 'id' }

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
        ($group) ORDER BY ($rank) DESC LIMIT ($limit)
      " --params $params
      # The first valid candidate in this pass is the most recent one. When
      # the recent window hit the limit, it already covered all 24 candidates.
      for candidate in ($matches | get command_line | uniq) {
        if not (try { valid-history-line $candidate } catch { false }) { continue }
        let suffix = $candidate | str substring --utf-8-bytes ($context.pos)..
        if $count == 1 { return [$suffix] }
        if $suffix in $hints { continue }
        $hints = $hints | append $suffix
        if ($hints | length) >= $count { return $hints }
      }
      if ($matches | length) == $limit { break }
    }
  }
  $hints
}

# Reedline appends the hint after the caret. Accept candidates whose span ends
# there and whose value extends the typed text. Nu reports spans in UTF-8 bytes.
def completion-suffixes [line: string, matches: list, count: int]: nothing -> list<string> {
  let end = $line | str length --utf-8-bytes
  mut hints = []
  for candidate in $matches {
    if $candidate.span.end? != $end { continue }
    let typed = $line | str substring --utf-8-bytes ($candidate.span.start)..
    if $candidate.value != $typed and ($candidate.value | str starts-with $typed) {
      let suffix = $candidate.value | str substring --utf-8-bytes ($typed | str length --utf-8-bytes)..
      if $count == 1 { return [$suffix] }
      if $suffix not-in $hints { $hints = $hints | append $suffix }
      if ($hints | length) >= $count { break }
    }
  }
  $hints
}

def completion-hints [line: string, count: int]: nothing -> list<string> {
  # Wait for a prefix before suggesting a completions-based argument. History
  # can still fill in the rest of a command after a space.
  if $line =~ '\s$' { return [] }

  # Nushell exposes the active token and argument position even inside a pipe.
  # Use that context to select the relevant completion source.
  let input = $line | commandline complete --input
  let token = $input.token.text
  let place = $input.place
  if ($token | is-empty) { return [] }

  if $place.kind? == 'flag-name' {
    # Ask for the active command's flags with the Carapace fallback suspended.
    let flags = with-env { DOTFILES_NU_AUTOSUGGESTING: '1' } {
      $line | commandline complete --detailed | where kind == 'flag'
    }
    return (completion-suffixes $line $flags $count)
  }

  # Use the built-in command and path sources during repaint. A partial first
  # argument can extend the recognized command name into a subcommand.
  let command = match $place.kind? {
    'command' => $token,
    'positional' if $place.index? == 0 => $"($place.command.0) ($token)",
    _ => null
  }
  let commands = if $command == null { [] } else {
    completion-suffixes $command ($command | commandline complete --type command --detailed) $count
  }
  if ($commands | length) >= $count { return $commands }

  # Directory-typed positions such as cd get directory-only suggestions.
  let type = if $place.shape? == 'directory' { 'directory' } else { 'path' }
  let paths = completion-suffixes $token ($token | commandline complete --type $type --detailed) $count
  if ($commands | is-empty) { return $paths }
  $commands | append $paths | uniq | first $count
}

def hints-for [context: record, count: int]: nothing -> list<string> {
  # A missing or unavailable history database can fall through to completions.
  let hints = try { history-hints $context $count } catch { [] }
  if ($hints | length) >= $count { return $hints }
  let completions = try { completion-hints $context.line $count } catch { [] }
  $hints | append $completions | uniq | first $count
}

export def autosuggest [context: record]: nothing -> any {
  # Append hints at the end of the line. A leading space marks a private draft.
  if ($context.line | is-empty) or $context.line =~ '^\s' or $context.pos != ($context.line | str length --utf-8-bytes) {
    return null
  }
  let cycle = $env.DOTFILES_NU_HINT_CYCLE?
  if $cycle.context? == $context { return ($cycle.hints | get $cycle.index) }

  let hint = try { history-hints $context 1 | get -o 0 }
  if $hint != null { return $hint }
  try { completion-hints $context.line 1 | get -o 0 }
}

def --env browse-history [step: int, entry: any] {
  let path = $nu.history-path
  if not $nu.history-enabled or ($path | is-empty) or not ($path | path exists) { return }
  if $step < 0 and $entry == null { return }

  # Walk the SQLite history by ID so browsing at an empty prompt doesn't have
  # to load the whole history. Returning past the newest restores the draft.
  let operator = if $step > 0 { '<' } else { '>' }
  let order = if $step > 0 { 'DESC' } else { 'ASC' }
  let id = $entry.id? | default 9223372036854775807
  let match = open $path | query db $"
    SELECT id, command_line FROM history WHERE id ($operator) :id
    ORDER BY id ($order) LIMIT 1
  " --params { id: $id } | get -o 0
  if $match == null and $step > 0 { return }

  $env.DOTFILES_NU_HISTORY_CYCLE = $match
  commandline edit --replace ($match.command_line? | default '')
}

export def --env cycle-autosuggestion [step: int] {
  let line = commandline
  let entry = $env.DOTFILES_NU_HISTORY_CYCLE?
  if ($line | is-empty) or $entry.command_line? == $line {
    browse-history $step (if ($line | is-empty) { null } else { $entry })
    return
  }

  if $line =~ '^\s' or (commandline get-cursor) != ($line | str length --grapheme-clusters) { return }
  let context = { line: $line, pos: ($line | str length --utf-8-bytes), cwd: $env.PWD }
  let current = $env.DOTFILES_NU_HINT_CYCLE?
  # Gather alternatives only after an explicit request. Repaints on ordinary
  # typing still stop at the first valid hint.
  let hints = if $current.context? == $context { $current.hints } else { hints-for $context 24 }
  if ($hints | is-empty) { return }
  let size = $hints | length
  let index = if $current.context? == $context { $current.index } else { 0 }
  $env.DOTFILES_NU_HINT_CYCLE = {context: $context, hints: $hints, index: (($index + $step + $size) mod $size)}
}
