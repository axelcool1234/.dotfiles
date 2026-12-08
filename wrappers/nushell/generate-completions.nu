# Return the first usable extern definition. Structured sources run first,
# followed by documentation and the executable's help when available.
def generate [nu_bin: path, command: record]: nothing -> string {
  let defaults = [carapace fish zsh man] ++ (if $command.hasExecutable { [help] } else { [] })
  let sources = $command.sources | default $defaults
  for source in $sources {
    # Each provider gets its own timeout because a completion script or an
    # executable's help may hang. A failure allows the next provider to run.
    let result = with-env { COMPLETION_COMMAND: $command.name, COMPLETION_SOURCE: $source } {
      ^timeout --kill-after=1s 5s $nu_bin --no-config-file -c 'generate completions $env.COMPLETION_COMMAND --source $env.COMPLETION_SOURCE' | complete
    }
    if $result.exit_code == 0 and ($result.stdout | str trim | is-not-empty) {
      return $result.stdout
    }
  }
  print --stderr $"No completions generated for ($command.name)"
  ''
}

def main [nu_bin: path] {
  # Nushell already knows its built-ins. Detect declarations in native vendor
  # scripts too, so the generated externs leave those commands to their authors.
  let builtins = scope commands | get name
  let native = glob $"($env.XDG_DATA_DIRS)/nushell/vendor/autoload/*.nu"
    | each --flatten {|file|
        open --raw $file
        | parse --regex '(?m)^\s*(?:export\s+)?extern\s+["\x27`]?(?<name>[^"\x27`\s\[]+)'
        | get name
      }
  # Generate independently in parallel and keep the original order in the
  # combined script so that rebuilds produce a stable declaration order.
  $env.completionCommands | from json
  | where {|command| $command.name not-in $builtins and $command.name not-in $native }
  | par-each --keep-order {|command| generate $nu_bin $command }
  | str join "\n\n"
  | save ($env.out | path join completions.nu)

  # Catch malformed generated Nu before it can break interactive startup.
  if not (nu-check --debug ($env.out | path join completions.nu)) {
    error make { msg: 'Generated Nushell completions failed to parse' }
  }
}
