# Only evaluate local flakes, and only on an explicit completion request.
def local-flake [flake: string]: nothing -> bool {
  $flake == '.' or $flake =~ '^(\./|\.\./|/|~/)'
}

def host-completions [nix: path, timeout: path, flake: string]: nothing -> list<string> {
  if not (local-flake $flake) { return [] }
  let result = (^$timeout 1s $nix eval --offline --no-write-lock-file --json
    --apply builtins.attrNames $"($flake)#nixosConfigurations" | complete)
  if $result.exit_code != 0 { return [] }
  $result.stdout | from json
}

export def complete-local-flake [token: record, words: list<string>, nix: path, timeout: path]: nothing -> any {
  let program = $words.0
  let command = $words.1?
  let typed = $token.text

  if $program == 'nh' and $command == 'os' {
    let previous = $words | drop 1 | last
    let joined_flag = $typed | str starts-with '--hostname='
    if $joined_flag or $previous in ['--hostname', '-H'] {
      let before_flag = if $joined_flag { $words | drop 1 } else { $words | drop 2 }
      let installable = $before_flag | skip 3 | where {|word| local-flake ($word | split row '#' | first) } | get -o 0
      let flake = ($installable | default $env.NH_OS_FLAKE? | default $env.NH_FLAKE? | default '.') | split row '#' | first
      let prefix = if $joined_flag { '--hostname=' } else { '' }
      return (host-completions $nix $timeout $flake
        | each {|host| $prefix + $host }
        | where {|value| $value | str starts-with $typed })
    }
  }

  if not ($typed | str contains '#') { return null }
  let flake = $typed | split row '#' | first
  if not (local-flake $flake) { return null }
  if $program == 'nh' and $command == 'os' {
    return (host-completions $nix $timeout $flake
      | each {|host| $"($flake)#($host)" }
      | where {|value| $value | str starts-with $typed })
  }

  if $program not-in ['nix', 'nom'] or $command not-in ['build', 'shell', 'develop', 'run', 'eval'] {
    return null
  }
  # Nix numbers arguments starting at 1. The installable follows the command
  # and the two fixed flags. Forward only that installable to the completer.
  let result = with-env {NIX_GET_COMPLETIONS: '4'} {
    ^$timeout 1s $nix $command --offline --no-write-lock-file $typed | complete
  }
  if $result.exit_code != 0 { return null }
  $result.stdout | lines | skip 1 | each {|line| $line | split row (char tab) | first }
}
