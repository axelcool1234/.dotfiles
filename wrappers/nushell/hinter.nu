# Keep validation lexical. History and suggestion hooks never evaluate a saved
# command, a glob, or an expression to find out what it might expand to.
const explicit_path = '^(?:/|\./|\.\./|~/)'

def literal-path [text: string]: nothing -> string {
  $text | str replace --regex r#'^(["`\x27])(.*)\1$'# '$2'
}

def external-command [name: string]: nothing -> string {
  let command = if ($name | str starts-with '~/') { $name | path expand --no-symlink } else { $name }
  '^' + $command
}

export def record-history-paths [line: string] {
  let history = $nu.history-path
  if (not $nu.is-interactive or not $nu.history-enabled or $env.config.history.file_format != 'sqlite'
    or $line =~ '^(\s|#|$)' or ($history | is-empty) or not ($history | path exists)) { return }

  # Capture paths before commands like mv and rm can change the filesystem.
  # An empty list records that no argument existed yet, as with a new output.
  let since = (((date now | into int) / 1000000) | math floor) - 2000
  let arguments = ast $line --flatten
    | where shape in [shape_directory shape_filepath shape_globpattern shape_externalarg shape_string]
    | each {|part| {shape: $part.shape, path: (literal-path $part.content)} }
    | where {|arg| ($arg.path | is-not-empty) and $arg.path !~ '^(?:-|\$)|[*?\[\]\\]' }
  if ($arguments | is-empty) { return }
  let required = $arguments | get path | uniq | where {|path| $path | path exists }
  # With no paths to recheck, an empty record only matters when legacy
  # validation would assume a new destination already existed.
  if ($required | is-empty) and not ($arguments | any {|arg| $arg.path =~ $explicit_path or $arg.shape in [shape_filepath shape_globpattern] }) {
    return
  }
  let session = history session

  # Reedline inserts the row before the pre-execution hook and leaves extra
  # JSON intact when it writes the exit status. Use that row's metadata so
  # history deletion also removes the paths. If two shells submitted the same
  # command here at once, leave the ambiguous rows alone.
  try {
    open $history | query db r#'
      WITH submitted AS (
        SELECT id FROM history
        WHERE command_line = :line AND cwd = :cwd AND session_id IS :session
          AND start_timestamp >= :since AND duration_ms IS NULL
        ORDER BY id DESC LIMIT 2
      )
      UPDATE history SET more_info = json_set(
        CASE WHEN json_type(more_info) = 'object' THEN more_info ELSE '{}' END,
        '$.dotfiles_required_paths', json(:paths)
      )
      WHERE id = (SELECT CASE WHEN COUNT(*) = 1 THEN MAX(id) END FROM submitted)
        AND CASE WHEN more_info IS NULL THEN TRUE
                 WHEN json_valid(more_info) THEN json_type(more_info) IN ('null', 'object')
                 ELSE FALSE END
    '# --params {line: $line, cwd: $env.PWD, session: (if $session == 0 { null } else { $session }), since: $since, paths: ($required | to json -r)} | ignore
  } catch { }
}

def valid-history-line [candidate: record]: nothing -> bool {
  # Older history rows have no recorded paths. Keep the lexical checks for
  # those rows, and keep checking directory targets and external executables
  # for every row.
  let required = if $candidate.more_info not-in [null 'null'] {
    try { ($candidate.more_info | from json).dotfiles_required_paths? }
  }
  if $required != null and not ($required | all {|path| $path | path exists }) { return false }

  let parts = ast $candidate.command_line --flatten
  $parts | all {|part|
    let path = literal-path $part.content
    let explicit = $path =~ $explicit_path

    # Leave patterned and escaped arguments to the shell at execution time.
    if $path =~ '[*?\[\]\\]' or $path == '-' {
      true
    } else if $part.shape == 'shape_directory' {
      # A standalone cd to the current logical directory is a no-op.
      # Preserve compound commands and cd --physical history.
      if ($parts | length) == 2 and $parts.0.content == 'cd' and ($path | path expand --no-symlink) == $env.PWD {
        false
      } else {
        try { ($path | path expand --strict | path type) == 'dir' } catch { false }
      }
    } else if $part.shape == 'shape_external' {
      ((which (external-command $path)) | is-not-empty) or (
        # Nu can replay a standalone directory as an implicit cd.
        ($parts | length) == 1 and $candidate.command_line !~ '^\s*\^'
        and ($env.config.auto_cd_implicit or $path =~ '^[./~\\]|/$')
        and (try { ($path | path expand --strict | path type) == 'dir' } catch { false })
      )
    } else if $required == null and ($explicit or $part.shape in [shape_filepath shape_globpattern]) {
      $path | path exists
    } else {
      true
    }
  }
}

def history-visibility []: nothing -> record {
  let session = if $env.config.history.isolation { history session } else { 0 }
  if $session == 0 { return {clause: '', params: {}} }

  # Match Reedline's isolated history navigation. The session ID is its
  # creation time in nanoseconds, and history timestamps are milliseconds.
  {
    clause: ' AND (session_id = :session OR start_timestamp < :session_start)'
    params: {session: $session, session_start: ($session // 1000000)}
  }
}

def history-hints [context: record, count: int]: nothing -> list<string> {
  let history = $nu.history-path
  if not $nu.history-enabled or $env.config.history.file_format != 'sqlite' or ($history | is-empty) or not ($history | path exists) { return [] }

  let db = open $history
  mut hints = []
  # BINARY compares bytes. The byte FF sorts after any continuation of a valid
  # UTF-8 prefix, including a prefix containing SQLite pattern characters.
  let bounds = "command_line > :prefix AND command_line < CAST(:prefix || X'FF' AS TEXT)"
  let window = 256
  let limit = 24
  let retry_limit = 64
  let visibility = history-visibility
  let cwd_params = $visibility.params | insert cwd $context.cwd
  let params = $cwd_params | insert prefix $context.line

  # Prefer the current directory even when its matching command is older.
  for local in [true false] {
    let filter = if $local { 'cwd = :cwd' } else { 'cwd IS NOT :cwd' }
    let recent_where = if $local { 'cwd = :cwd' } else { 'TRUE' }
    let recent = $"\(SELECT id, command_line, cwd, more_info FROM history
      WHERE ($recent_where)($visibility.clause) ORDER BY id DESC LIMIT ($window))"
    mut rejected = []

    # Check recent rows before seeking older matches in Reedline's command_line
    # index. The cwd index keeps the recent window cheap even in a new directory.
    for source in [$recent 'history INDEXED BY idx_history_cmd'] {
      let scope = if $source == $recent { '' } else { $visibility.clause }
      if $local and $source != $recent {
        # The local window covered a small directory's entire history. Check
        # for an older row before scanning a common prefix from other directories.
        let older = $db | query db $"
          SELECT EXISTS\(SELECT 1 FROM history
            WHERE cwd = :cwd($visibility.clause) LIMIT 1 OFFSET ($window)) AS found
        " --params $cwd_params | get 0.found
        if $older == 0 { break }
      }

      mut reached_limit = false
      for batch_size in [$limit $retry_limit] {
        let distinct = $count > 1 or $batch_size == $retry_limit
        let group = if $distinct { 'GROUP BY command_line' } else { '' }
        # With a single MAX aggregate, SQLite takes the other selected fields
        # from that same row. Recorded paths belong to the newest occurrence.
        let rank = if $distinct { 'MAX(id)' } else { 'id' }
        let matches = $db | query db $"
          SELECT command_line, more_info, ($rank) AS newest
          FROM ($source) WHERE ($filter) AND ($bounds)($scope)
          ($group) ORDER BY newest DESC LIMIT ($batch_size)
        " --params $params
        for candidate in $matches {
          if $candidate.command_line in $rejected { continue }
          if not (try { valid-history-line $candidate } catch { false }) {
            $rejected = $rejected | append $candidate.command_line
            continue
          }
          let suffix = $candidate.command_line | str substring --utf-8-bytes ($context.pos)..
          if $count == 1 { return [$suffix] }
          if $suffix in $hints { continue }
          $hints = $hints | append $suffix
          if ($hints | length) >= $count { return $hints }
        }

        # A full batch may contain duplicates or distinct stale entries. Try
        # one wider, deduplicated batch before giving up on this part of history.
        $reached_limit = ($matches | length) == $batch_size
        if not $reached_limit { break }
      }
      if $reached_limit { break }
    }
  }
  $hints
}

# Reedline appends the hint after the caret. Accept candidates whose span ends
# there and whose value extends the typed text. Nu reports spans in UTF-8 bytes.
def completion-suffixes [line: string, matches: list, count: int, quote?: string]: nothing -> list<string> {
  let end = $line | str length --utf-8-bytes
  mut hints = []
  for candidate in $matches {
    if $candidate.span.end? != $end { continue }
    let typed = $line | str substring --utf-8-bytes ($candidate.span.start)..
    let value = if $quote == null or ($candidate.value | str starts-with $typed) {
      $candidate.value
    } else {
      # Nu's path completer can choose a different kind of quote. Its display
      # override holds the unescaped path. Re-quote it to extend the text the
      # user already typed, without replacing any part of the draft.
      let path = $candidate.display_override? | default $candidate.value
      # Quoting a leading tilde can disable home expansion for an external
      # command, so only adapt paths whose meaning survives the new quoting.
      if $path =~ '^~(?:/|$)|\p{Cc}' { continue }
      if $quote == '"' {
        $path | to json -r
      } else {
        if ($path | str contains $quote) { continue }
        $quote + $path + $quote
      }
    }
    if $value != $typed and ($value | str starts-with $typed) {
      let suffix = $value | str substring --utf-8-bytes ($typed | str length --utf-8-bytes)..
      if $count == 1 { return [$suffix] }
      if $suffix not-in $hints { $hints = $hints | append $suffix }
      if ($hints | length) >= $count { break }
    }
  }
  $hints
}

# Follow the unique directory chain. Stop at files, branches, symlinks,
# or names that need Nu quoting so the result can extend the current draft.
def descend-directory [value: string]: nothing -> string {
  mut path = $value | str trim --right --char '/' | path expand --no-symlink
  mut result = $value
  while ($path | path type) == 'dir' {
    let entries = try { ls --short-names $path | first 2 } catch { [] }
    if ($entries | length) != 1 or $entries.0.type != 'dir' or $entries.0.name !~ '^[\p{L}\p{N}_.-]+$' { break }
    let name = $entries.0.name
    $result = $result + $name + '/'
    $path = $path | path join $name
  }
  $result
}

def command-path-hints [token: string, auto_cd: bool, count: int]: nothing -> list<string> {
  let matches = $token | commandline complete --type path --detailed
  # Keep filesystem access bounded during repaint. Explicit cycling and F4
  # can search the rest of a broad prefix in a large directory.
  let matches = if $count == 1 { $matches | first 96 } else { $matches }
  mut hints = []
  # Check executable bits in batches and stop once we can fill the hint.
  # Running which for every match made broad prefixes in large directories slow.
  for group in ($matches | chunks 16) {
    let candidates = $group | each {|match|
      let program = if $match.kind != 'directory' {
        external-command ($match.display_override? | default $match.value)
      }
      $match | insert program $program
    }
    let programs = $candidates | get program | compact
    let runnable = if ($programs | is-empty) { [] } else {
      which ...$programs | get command | each {|name| '^' + $name }
    }
    let usable = $candidates | where {|match|
      if $match.kind == 'directory' { $auto_cd } else { $match.program in $runnable }
    }
    let suffixes = completion-suffixes $token $usable ($count - ($hints | length))
    $hints = $hints | append $suffixes
    if ($hints | length) >= $count { break }
  }
  $hints
}

def command-head-hints [line: string, token: record, count: int]: nothing -> list<string> {
  let before = $line | str substring --utf-8-bytes 0..<$token.span.start
  let builtin_only = $before | str ends-with '%'
  let scoped = $builtin_only or ($before | str ends-with '^')
  let path = ($token.text | str contains '/') and not $builtin_only

  let commands = if $path {
    []
  } else if $scoped {
    # The native parser retains the ^ and % scopes when given the full draft.
    let matches = $line | commandline complete --detailed | where kind == 'command'
    completion-suffixes $line $matches $count
  } else {
    completion-suffixes $token.text ($token.text | commandline complete --type command --detailed) $count
  }
  if ($commands | length) >= $count or $builtin_only { return $commands }

  # Only a standalone directory can auto-cd. For an explicit command path,
  # offer runnable files, but leave ordinary file arguments to other sites.
  let auto_cd = $before == ''
  let remaining = $count - ($commands | length)
  let paths = if $path {
    command-path-hints $token.text $auto_cd $remaining
  } else if $auto_cd {
    completion-suffixes $token.text ($token.text | commandline complete --type directory --detailed) $remaining
  } else {
    []
  }
  $commands | append $paths | uniq
}

def completion-hints [line: string, count: int]: nothing -> list<string> {
  # Wait for a prefix before suggesting a completions-based argument. History
  # can fill in after a space, and a space inside a quote still belongs to the
  # active token. Let Nushell find that token when the draft contains quotes.
  if $line =~ '\s$' and $line !~ r#'["`\x27]'# { return [] }

  # Nushell exposes the active token and argument position even inside a pipe.
  # Use that context to select the relevant completion source.
  let input = $line | commandline complete --input
  let token = $input.token.text
  let place = $input.place
  if ($token | is-empty) { return [] }
  if $place.kind? == 'command' { return (command-head-hints $line $input.token $count) }

  let kind = match $place.kind? {
    'flag-name' => 'flag',
    'variable' => 'variable',
    'cell-path' => 'cell-path',
    _ => null
  }
  if $kind != null {
    # Wait for a name prefix, as with ordinary completion-based hints.
    if ($kind == 'variable' and $token == '$') or ($kind == 'cell-path' and ($token | str ends-with '.')) { return [] }

    # Use the parsed site for flags, variable names, and record fields such as
    # $env.PATH. Their spans refer to the full draft, even inside a pipeline.
    # Keep Carapace and flake evaluation off the repaint path.
    let matches = with-env { DOTFILES_NU_AUTOSUGGESTING: '1' } {
      $line | commandline complete --detailed | where kind == $kind
    }
    return (completion-suffixes $line $matches $count)
  }

  # Use the built-in command and path sources during repaint. A partial first
  # argument can extend the recognized command name into a subcommand.
  let command = match $place.kind? {
    'positional' if $place.index? == 0 => $"($place.command.0) ($token)",
    _ => null
  }
  let commands = if $command == null { [] } else {
    completion-suffixes $command ($command | commandline complete --type command --detailed) $count
  }
  if ($commands | length) >= $count { return $commands }

  # Directory-typed positions such as cd get directory-only suggestions.
  let type = if $place.shape? == 'directory' { 'directory' } else { 'path' }
  let matches = $token | commandline complete --type $type --detailed
  let quote = if $token =~ r#'^["\x27]'# { $token | str substring 0..<1 }
  let paths = completion-suffixes $token $matches $count $quote
  if $place.command.0? == 'cd' and $type == 'directory' and ($matches | length) == 1 and ($paths | length) == 1 {
    let value = $matches.0.value
    if $value =~ '^[/~\p{L}\p{N}_.-]+/$' {
      let extended = descend-directory $value
      return [($extended | str substring --utf-8-bytes ($token | str length --utf-8-bytes)..)]
    }
  }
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

export def autosuggestion-menu [buffer: string]: nothing -> list<record> {
  # A leading space marks a private draft. An empty line has no prefix to match.
  if ($buffer | is-empty) or $buffer =~ '^\s' { return [] }

  # The menu receives the text up to the caret. Show each complete candidate,
  # then insert only its suffix at the caret using Reedline's byte offsets.
  let cursor = $buffer | str length --utf-8-bytes
  hints-for {line: $buffer, pos: $cursor, cwd: $env.PWD} 24
  | each {|suffix| {
      value: $suffix
      display_override: ($buffer + $suffix)
      span: {start: $cursor, end: $cursor}
    } }
}

def selected-suffix [context: record, cycle: record]: nothing -> any {
  if $cycle.context.cwd != $context.cwd or not ($context.line | str starts-with $cycle.context.line) { return null }
  let chosen = $cycle.context.line + ($cycle.hints | get $cycle.index)
  if $chosen != $context.line and ($chosen | str starts-with $context.line) {
    $chosen | str substring --utf-8-bytes ($context.pos)..
  }
}

export def autosuggest [context: record]: nothing -> any {
  # Append hints at the end of the line. A leading space marks a private draft.
  if ($context.line | is-empty) or $context.line =~ '^\s' or $context.pos != ($context.line | str length --utf-8-bytes) {
    return null
  }
  let cycle = $env.DOTFILES_NU_HINT_CYCLE?
  if $cycle != null {
    # Keep the chosen suggestion when the draft consumes part of its prefix.
    let suffix = selected-suffix $context $cycle
    if $suffix != null { return $suffix }
  }

  let hint = try { history-hints $context 1 | get -o 0 }
  if $hint != null { return $hint }
  try { completion-hints $context.line 1 | get -o 0 }
}

def --env browse-history [step: int, entry: any] {
  let path = $nu.history-path
  if not $nu.history-enabled or $env.config.history.file_format != 'sqlite' or ($path | is-empty) or not ($path | path exists) { return }
  if $step < 0 and $entry == null { return }

  # Walk the SQLite history by ID so browsing at an empty prompt doesn't have
  # to load the whole history. Returning past the newest restores the draft.
  let operator = if $step > 0 { '<' } else { '>' }
  let order = if $step > 0 { 'DESC' } else { 'ASC' }
  let id = $entry.id? | default 9223372036854775807
  let visibility = history-visibility
  let params = $visibility.params | insert id $id
  let match = try {
    open $path | query db $"
      SELECT id, command_line FROM history WHERE id ($operator) :id($visibility.clause)
      ORDER BY id ($order) LIMIT 1
    " --params $params | get -o 0
  } catch { return }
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
  let index = if $current.context? == $context {
    $current.index
  } else if $current != null {
    let retained = selected-suffix $context $current
    $hints | enumerate | where item == $retained | get -o 0.index | default 0
  } else { 0 }
  $env.DOTFILES_NU_HINT_CYCLE = {context: $context, hints: $hints, index: (($index + $step + $size) mod $size)}
}
