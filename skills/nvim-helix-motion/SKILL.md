---
name: nvim-helix-motion
description: Add, fix, or audit Neovim motions, selections, edits, and keymaps that should behave like Helix in this dotfiles repo, especially under `wrappers/neovim/lua/axelcool1234/helix/` and `remaps.lua`.
metadata:
  short-description: Implement Helix-compatible Neovim motions
---

# Neovim Helix Motion

Use this skill for the dotfiles repo's plugin-free Helix emulation layer. Local
selections and multicursor behavior are not delegated to a cursor plugin.

## Inspect the Relevant Sources

Read the local implementation before making nontrivial changes; this skill is a
map, not a substitute for current code.

- `wrappers/helix.nix` for local Helix overrides
- `wrappers/neovim/lua/axelcool1234/remaps.lua` for Neovim mappings
- `wrappers/neovim/lua/axelcool1234/helix/position.lua`
- `wrappers/neovim/lua/axelcool1234/helix/range.lua`
- `wrappers/neovim/lua/axelcool1234/helix/selection.lua`
- `wrappers/neovim/lua/axelcool1234/helix/transaction.lua`
- `wrappers/neovim/lua/axelcool1234/helix/state.lua`
- the behavior module involved: usually `motion.lua`, `match.lua`, `insert.lua`,
  or `init.lua`
- the corresponding files under `wrappers/neovim/tests/`, especially
  `selection_model.lua` for coordinate/model changes and `match.lua` for the
  `m` family

Compare stock Helix behavior, local overrides, and the existing Neovim
implementation. Local overrides win. For example, this repo maps `H`/`L` to
previous/next buffer and `g.k` to hover.

## Coordinate and Selection Model

Keep these layers distinct:

- A cell position is `{ row, grapheme_col }`, both 1-indexed. It identifies a
  selectable grapheme or the synthetic newline cell.
- A boundary is a gap between cells, represented by `{ row, col }`; its column
  is a 0-indexed grapheme boundary.
- Neovim, Tree-sitter, LSP, and extmark APIs use byte columns. Convert only at
  an adapter boundary in `position.lua`.
- `Range` stores directional, half-open `anchor` and `head` boundaries. Use
  methods such as `:anchor_cell()`, `:cursor()`, `:start_cell()`, `:end_cell()`,
  `:byte_range()`, `:text()`, and `:is_empty()`. Its explicit kind distinguishes
  a cursor cell, a selected span, and an empty insertion point; do not infer
  that intent from byte width or add parallel cached cell fields.
- `Selection` owns normalized ranges plus the primary index. Pass it across
  command/state/history boundaries as one value; never encode the primary by
  moving its range to array index 1.
- `Transaction` owns buffer edits and range tracking. Commands describe edits
  in logical boundaries; transaction code performs byte conversion and extmark
  tracking.
- `state.lua` owns per-window, per-buffer selections, mode flags, and rendering.
  Preferred display columns and exceptional visual cursor cells live on each
  `Range`, not in parallel arrays.

Grapheme columns are not byte offsets or Unicode scalar counts. Always use the
grapheme helpers in `position.lua`; regressions should cover multibyte text such
as `∀` and multi-codepoint grapheme clusters.

Newline is a first-class selectable cell, including the terminal LF when
`position.has_final_newline()` is true. The boundary after that LF is on a
logical row beyond the physical buffer. Use `boundary_to_extmark()` to track
that boundary and `boundary_to_byte()` for physical text APIs. The same
logical range supplies its newline to yanks and transactions.
Use `logical_line_count()` for motions or selection cloning that can reach
the empty EOF row. The Neovim window cursor projects that position onto the
end of the last physical line.

## Implementation Rules

1. Identify the Helix command and observable behavior, not only its key. Treat
   notation such as `ms<char>` as a prompted command family.

2. Choose a constructor that states intent: `range.cursor_cell()` for a block
   cursor, `range.from_span_cells()` for an inclusive selected span (including
   a one-grapheme selection), and `range.empty()` for an insertion boundary.
   Use `range.from_boundaries()` internally and `range.from_byte_range()` only
   at an external byte-coordinate adapter. Do not recreate a generic
   `from_cells` constructor or a boolean `point` option.

3. Read selections through `state.current_selection()` or
   `state.preview_selection()` and publish them through
   `state.set_preview_selection()`. Use `selection:primary()`, `:transform()`,
   `:transform_iter()`, `:filter()`, and the other Selection methods. The old
   range-array state APIs are intentionally absent.

4. Preserve direction explicitly. Decide where both anchor and cursor land,
   including after edits. Do not normalize away backward selections unless the
   Helix command does so.

5. Transform all active ranges together. The primary cursor is the real Neovim
   cursor; other cursors and highlights are renderings of the same selection
   model, not a separate source of truth.

6. Route buffer changes through `Transaction`. Prefer
   `Transaction:track_selection()` and consume `apply().selection`. For edits
   performed by native commands or LSP, use the narrow
   `transaction.track_selection()` escape hatch. Range-level tracking remains
   appropriate for individual inserted spans. Use semantic affinity (`inside`,
   `outside`, `before`, or `after`) instead of raw extmark gravity choices, and
   do not calculate later edits from already-shifted buffer contents.

7. Keep undo history separate from edit construction. `history.undo_scope()`
   brackets native or transaction edits and restores complete Selections; it
   is not the edit transaction itself.

8. Route insert-driven operations through `insert.lua`. One insert session
   normally forms one undo block and synchronizes secondary ranges from the
   local insert-session state.

9. Keep byte math at adapters. Prefer `boundary_to_byte`, `boundary_from_byte`,
   `byte_before_cell`, `byte_after_cell`, `byte_col0_from_grapheme_col`, and
   `grapheme_col_from_byte_col0`. Do not use `#line` as a logical column or pass
   grapheme columns directly to Neovim APIs.

10. Reuse `compare_cells`, `cells_equal`, `next_pos`, `prev_pos`,
   `supports_column`, `is_newline_pos`, and display column helpers rather than
   duplicating coordinate comparison or row/column traversal.

11. Keep pure policies out of `init.lua`: extend focused modules such as
    `integer.lua`, `case.lua`, and `surround.lua`. `init.lua` should coordinate
    prompts, state, history, and editor APIs rather than duplicate algorithms.

Consult the command-specific expectations when changing surround, cursor
cloning, vertical motion, matching, or Tree-sitter commands.
[Motion behavior](references/behavior.md)

## Validation

Use the real Nix-built wrapper where practical:

```bash
nix run .#neovim -- --headless '+lua print("wrapper-ok")' +qa!
```

New files must be visible to the Git-based Nix source snapshot. `git add -N`
is sufficient to make an untracked path visible without staging its contents.

Run the focused harnesses relevant to the change. For model or Unicode work,
include at least:

```bash
nix run .#neovim -- --headless -u NONE \
  --cmd 'set runtimepath+=/absolute/path/to/.dotfiles/wrappers/neovim' \
  -l wrappers/neovim/tests/selection_model.lua
```

Also run `word_motion.lua`, `jumplist.lua`, `match.lua`, `motion.lua`, or
`parity.lua` as appropriate. Run mapping- and Tree-sitter-driven harnesses with
the real wrapper initialization (without `-u NONE`); those harnesses load
`remaps.lua` explicitly because startup events are not reliable in headless
chunks. Model tests should stay independent of mappings. A test should assert observable buffer text,
selection text, direction, cursor cell, range count, or undo behavior—not only
that a mapping exists.

Headless `feedkeys()` and mapping-description checks can differ from live UI
behavior. Treat a known headless limitation separately from model/edit
regressions, and use direct command calls for Unicode and transaction tests when
possible.

### Differential Testing

The local Helix clone at `~/Projects/helix` has a `headless-replay` branch
with `--keys` enabled by the Rust `integration` feature. Build it with
`cargo build --locked -p helix-term --features integration --bin hx`. Use the
Helix revision pinned by `modded-helix` in `flake.lock` and pass the wrapper's
config path from `hx --health` when testing local bindings.

```bash
~/Projects/helix/target/debug/hx --config /path/to/config.toml --keys '2x' fixture.txt
```

Replay sends Helix macro notation through the real keymap and emits JSON with
the final buffer text, mode, ordered ranges, and primary index. The directed
anchor and head and the cursor are zero-based UTF-8 byte offsets. Compare those
observations against Neovim's real mappings. Run from matching starting states
on identical fixture bytes. A freshly opened file can start with a lone cursor
while typing the same text can leave a Neovim selection active. Test both
entry points when relevant and make final newlines explicit in file fixtures.
Check local mappings and the recorded decisions before classifying a mismatch.
[Intentional differences](references/behavior.md#intentional-differences)

If replay fails, inspect and repair the `--keys` implementation on the local
`headless-replay` branch as part of the differential test. Rebuild it, run the
`replay_keys_reports_directed_byte_offsets` integration test, and rerun the
fixture that exposed the failure. Preserve Helix's motion behavior and
derive the comparison from the state after real key dispatch.

For broader exploration, run the opt-in motion fuzzer with a current Neovim
wrapper and the same Helix config. It generates valid key sequences and
reports a reduced JSON fixture on the first difference.

```bash
neovim_out=$(nix build --no-link --print-out-paths .#neovim)
nix shell nixpkgs#python3 -c python3 -B wrappers/neovim/tests/differential/fuzz.py \
  --nvim "$neovim_out/bin/nvim" --helix-config /path/to/config.toml --seed 42 --start all
```

Use `--family` to focus on `word`, `find`, `lines`, `vertical`, `brackets`, or
`treesitter`. The bracket family covers `mm`, `mim`, `mam`, explicit pairs
including quotes and dollars, `mdm`, and `mrm` with a replacement character.
The Tree-sitter family covers syntax selection, siblings, parent boundaries,
direct textobject selection, and `[`/`]` textobject navigation. Use
`--keep-going` to report all sampled differences. Save the JSON after
`Replay:` to a file and pass it with
`--replay` to reproduce the case. Discuss bracket differences with the user
before changing behavior. Check the existing expectations in
`wrappers/neovim/tests/match.lua` and record the starting cursor, keys, and
result in each editor.

Use `--family endpoints --language LANGUAGE` for bracket boundary bugs.
Each trial starts on the opening and closing tokens of the same known pair
with the same command. Check both replays even when one endpoint works.
The runner checks the expected cursor, selection span, or delimiter edit
against each editor independently, so it can report a shared mistake.
Endpoint replays store the byte spans of both tokens. `--cases` counts paired
trials in this family, so each trial runs two comparisons.

`--start all` tries the same fixture and motions from a fresh cursor, after
typing with an active selection retained, and with two selections and a
chosen primary. Use `--start typed` or `--start multi` to focus on one setup.
The runner checks the setup before testing the motions.

Use `--language` to synthesize Bash, C, C++, CSS, HTML, JavaScript, JSON,
Lean, Lua, Nix, Python, Rust, TOML, TSX, TypeScript, Typst, or YAML. Repeat
`--language` to rotate through languages in one run or `--file PATH` to
sample existing UTF-8 source files.
The runner copies the file bytes and basename into a scratch workspace and
verifies that both editors loaded a parser. Source runs rotate through all
six motion families by default. Give each language at least six cases to cover
every family. Source replays preserve the file and starting UTF-8 byte offset
while minimizing the key sequence. Use `HELIX_RUNTIME` with the Helix runtime
in the Nix store reported by `hx --health`.

```bash
nix shell nixpkgs#python3 nixpkgs#tinymist -c env HELIX_RUNTIME=/path/to/helix-runtime \
  python3 -B wrappers/neovim/tests/differential/fuzz.py \
  --nvim "$neovim_out/bin/nvim" --helix-config /path/to/config.toml \
  --language typst --family brackets --lsp --seed 42 --keep-going
```

`--lsp` waits for an initialized server in each editor before replaying keys.
Use `nixpkgs#clang-tools` for C and C++, `nixpkgs#lua-language-server` for Lua,
`nixpkgs#typescript-language-server` and `nixpkgs#typescript` for JavaScript,
TypeScript, and TSX, and `nixpkgs#tinymist` for Typst. Use `nixpkgs#ty` for
Python, `nixpkgs#nil` for Nix, and
`nixpkgs#rust-analyzer`, `nixpkgs#cargo`, and `nixpkgs#rustc` for Rust.
For Lean, expose `lake` on PATH and set `ELAN_TOOLCHAIN` to an
installed toolchain when using Elan. Both replay adapters suppress Lean
infoview auto-opening so opening the split cannot reset a tested mode.
Source project files run in the scratch workspace with minimal project
markers, so imported modules and project settings may differ from the
original workspace. The Helix integration binary needs `--at-byte` and
`--wait-lsp` for these runs.

Repeat `--corpus DIR` to sample real source from tracked UTF-8 files under
Git directories. Sampling uses the working file bytes, rotates through
languages, and considers files up to 64 KiB. Repeat `--language` to filter.
Tree-sitter supplies cursor locations in host and injected syntax. The
runner favors under-sampled node types, including multiline nodes. Use
`--family endpoints` to sample paired syntax tokens from those files.
By default, LSP corpus runs sample languages with a configured replay server.
Markdown is available for syntax tests.

```bash
nix shell nixpkgs#python3 -c env HELIX_RUNTIME=/path/to/helix-runtime \
  python3 -B wrappers/neovim/tests/differential/fuzz.py \
  --nvim "$neovim_out/bin/nvim" --helix-config /path/to/config.toml \
  --corpus wrappers/neovim --corpus "$HOME/Projects/helix/book/src" \
  --seed 42 --cases 48 --logical-lines --keep-going \
  --save-replays /tmp/helix-corpus-replays
```

`--save-replays DIR` stores the full fixture, recorded states, and checks
for each failure. The terminal report gives the path, original source, and
starting syntax node when available. Pass the saved file to `--replay`.

Use `--logical-lines` for a shared unwrapped layout on long source lines.
The Helix config must have soft wrapping disabled. The flag disables
Neovim wrapping for the replay and is saved in the replay JSON. Without
it, runs use each editor's configured wrapping and headless viewport.

`--family history` exercises select-mode, word, and cloned-cursor deletes.
It checks text after deletion, undo, redo, and a second undo. Each undo
should restore the original bytes and redo should reproduce that editor's
deletion. It also reports when the editors delete different text even
though both undo cleanly. Use this family on real files to exercise edits
around Unicode, indentation, and multiline syntax.

`--family edits` selects repeated matches with `%` and `s` and verifies the
byte ranges, cursor direction, and primary before editing. Each editor is
checked against the expected bytes after the edit, undo, redo, and second
undo. Cases exercise insert with Backspace, append, change, delete, replace,
and yank/paste.
Generated buffers also rotate distinct selection contents with `Alt+(` and
`Alt+)`. Use 36 generated cases to cover each command with LF and CRLF and a
present or absent final newline. With `--file`, `--language`, or `--corpus`,
the runner selects repeated literal words in source. Use `--lsp` to repeat
the checks with the language server active. A saved replay runs the same
checks and reports the first failing checkpoint.

`--family macros` records and replays short programs with `Q` and `q`.
It compares each editor's text, mode, and directed selections against the
same program executed directly in that editor. Cases vary the register,
repeat count, replay location, and multi-selection setup. Some record a
second macro and call it from the first. Programs cover prompted searches,
cancellation, Unicode insert and replace, and syntax motions. Use
`--start all` to vary the state at recording time. `--corpus`, `--language`,
and `--lsp` also work with this family. Replay JSON keeps both key sequences
and saves the inline snapshot for each editor that differs.

`--family syntax-history` checks two to five `Alt-o` expansions and then
replays `Alt-i` through each editor's own history. Expansion must contain
the previous ranges and preserve their direction when ranges remain separate.
Shrink must restore the exact directed ranges, cursor, and primary. The
editors may use different parse trees and reach the root at different depths.
Corpus runs sample both edges of syntax nodes, including injected nodes.
Generated runs interleave complete fixtures with fixtures missing a closing
token to exercise parser recovery while editing. Use `--language`, `--file`,
or `--corpus` with this family.

When useful, port behavioral cases from:

- `~/Projects/helix/helix-term/tests/test/movement.rs`
- `~/Projects/helix/helix-term/tests/test/commands.rs`
- `~/Projects/helix/helix-core/src/selection.rs`
- `~/Projects/helix/helix-core/src/transaction.rs`
- `~/Projects/helix/helix-core/src/surround.rs`

## Completion Check

- Coordinate space is explicit at every external API boundary.
- Multibyte graphemes and newline cells were considered.
- Range direction, primary selection, and preferred display columns survive.
- Multi-range edits return a complete Selection from one transaction with
  semantic affinity.
- No legacy selection-entry properties or byte-based logical column math were
  reintroduced.
- No range-array state compatibility API or ambiguous range constructor was
  reintroduced.
- Relevant focused harnesses and a load/syntax check were run.
