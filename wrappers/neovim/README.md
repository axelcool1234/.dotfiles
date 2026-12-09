# Neovim wrapper maintenance

[default.nix](default.nix) pins Neovim, supplies its runtime parsers and plugins,
and applies the local patches. [init.lua](init.lua) starts the user
configuration. Build and test the wrapper through the flake so the runtime,
Tree-sitter queries, plugins, and Neovim binary come from the same build.

When advancing the Neovim pin, compare its shipped runtime queries against
the parser revisions in the wrapper. The 0.13 update aligns the C, diff,
Markdown, Markdown inline, and Vimdoc parsers with the release. Include
Tree-sitter-driven motion and match tests alongside the normal startup check.

## Helix behavior on Neovim 0.13

The Helix layer owns selection direction, the primary selection, grapheme
boundaries, the logical final newline, and selection snapshots for undo and redo.
Neovim owns the secondary insert cursors and their edits. The bridge in
[helix/insert.lua](lua/axelcool1234/helix/insert.lua) places the secondary cursors
in the `nvim.multicursor` extmark namespace for insert, change, append, and
`o`/`O` sessions. Keep the native cursor IDs separate from the extmarks that
track Helix endpoints. The latter also account for backward selections and the
virtual row after the final newline.

Neovim mirrors preview text while Insert mode is active. At the end it removes
the preview and replays captured input at each cursor. Insert completion, cursor
movement, indentation, and other context-sensitive actions depend on that
replay. The bridge queues selection restoration after the native commit and
before the next queued Normal-mode key. Changing this ordering can make
`<Esc>u` or macro playback see the wrong selection. Test input through an
embedded child with a real input loop, as
[native_multicursor.lua](tests/native_multicursor.lua) does.
[Neovim multicursor API](https://neovim.io/doc/user/repeat/#mcursor-api)

Stock 0.13 can populate a separate `gv` area per cursor using `zqgn`. In
an embedded input probe with `abc first` and `abcdef second`, searching for
`abc\%(def\)\?` and running `zqgn` followed by `gvd` removed both matches at
their own lengths.
Setting an extmark at the start of the second row with `end_col = 6` and
then typing `gvd` after a primary `vll<Esc>` removed only `abc`. A point
extmark at the same location replayed `x` at both positions. The native
namespace API can place a cursor, while `zqgn` also initializes its previous
Visual area. Recheck the ranged extmark probe if upstream adds a way to set
cursor-local Visual areas from Lua. That capability would let the wrapper
hand arbitrary Helix selection spans to native Visual edits. Test backward
selections, final newlines, and undo snapshots before changing that path.
[Native Visual sequences and multicursor placement](https://neovim.io/doc/user/repeat/#mcursor)

`CmdAtom` captures a command's input and resolution. In this config the
find-character mappings use a command RHS so that the count and character are
available in the atom. Reverse repeat still needs a way to construct the
opposite motion. `history.lua` sends counted undo and redo to Neovim and
looks up the selection snapshot at the revision reported by `changenr()`.
[History](lua/axelcool1234/helix/history.lua) ·
[Neovim semantic repeat](https://neovim.io/doc/user/repeat/#cmdatom)

Ordinary ranges use one ranged extmark with explicit gravity at both endpoints.
The transaction layer keeps separate marks for exceptional visual cursor and
anchor positions. Edits use the 0.13 string input to the buffer APIs, including
linewise paste and replacement through the logical final newline. For a string,
`nvim_buf_set_lines()` consumes one trailing LF and `nvim_buf_set_text()`
preserves it as a physical separator. The transaction layer accounts for that
difference when the final LF belongs to `endofline`.

Resolve each edit's byte offsets against the original buffer before the first
write. A combining mark inserted by a later range can join the preceding
grapheme while applying edits from the bottom up. Recomputing the preceding
edit's end column at that point can consume the mark. The prepared offsets
retain the logical EOF row so an insertion can materialize an earlier
replacement's end row. Check combining characters, NUL bytes, a blank row
before EOF, and undo when changing these paths.
[Buffer API](https://neovim.io/doc/user/api/#nvim_buf_set_text()) ·
[Transactions and tracking](lua/axelcool1234/helix/transaction.lua)

The combining-mark regression exercises undo, redo, earlier, and later.
A 3,000-case probe compared the transaction bytes to replacements
assembled from the original text. The previous wrapper had 707 mismatches
and the byte-offset fix matched every case.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Selection model tests](tests/selection_model.lua)

### Selection state and snapshots

`state.lua` owns the per-window, per-buffer selection and the snapshots
used by jumps, incremental search, Flash, and formatting. Each view
reuses its resolved selection until a new selection is published or the
buffer changedtick or `endofline` changes. Toggling `endofline` can move
the logical EOF boundary on its own. When the text changes, the next read
resolves the native marks and drops the old preferred display columns.
Callers get independent ranges, and a primary-only read copies just that
range. The undo snapshot takes its own copy directly from the resolved
selection.
[Selection state](lua/axelcool1234/helix/state.lua) ·
[Neovim changedtick API](https://neovim.io/doc/user/api/#nvim_buf_get_changedtick())

The selection model test checks both views of a shared buffer and compares
cached reads against freshly resolved extmarks through seeded Unicode
edits, undo, redo, and final newline changes.
[Selection model tests](tests/selection_model.lua)

### Undo navigation

`u` and `U` pass the mapping count to native `u` and `CTRL-R`.
Lua calls default to one step. Neovim follows its active branch, including
native edits that have no selection snapshot. The wrapper closes the open
undo block first because Neovim can otherwise reduce a counted undo to one
step inside a queued command sequence. Earlier and later keep Neovim's
chronological navigation.
[History](lua/axelcool1234/helix/history.lua) ·
[Neovim undo commands](https://neovim.io/doc/user/undo/#undo-commands)

One wrapper edit can occupy several native revisions. This occurs when a
multicursor Insert session starts on a materialized logical EOF row. When a
recorded edit spans a gap in sequence numbers, the undo planner reads the
active branch from `undotree()`. It counts the enclosed revisions as one
edit when both endpoints are on that branch. The landing revision restores
the directed selection, its primary and preferred columns, and the final
newline. History captures an owned copy of the resolved selection and
revalidates its ranges when restoring it.
[Undo step planner](lua/axelcool1234/helix/undo_steps.lua) ·
[Native undo tree](https://neovim.io/doc/user/vimfn/#undotree())

Run `--family counted-history --cases 64 --seed 61297` to compare counted
undo and redo, branch edits, multicursor Insert, and Select mode with Helix.
Seeds 61297 and 77319 matched across all 128 cases. The previous wrapper
differed in 18 of the first 48 cases with seed 61297.
The undo planner test checks 28,440 seeded comparisons across active paths
and alternate branches. The parity tests also cover unsnapshotted native
edits and counted undo through logical EOF insertion.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Undo planner tests](tests/undo_steps.lua)

The history fixture starts with 120 selections and 20 undoable edits.
The previous wrapper reaches the same revision with 20 single-step
mappings. The updated wrapper uses `20u` or `20U`. The rotation fixture
measures the cost of recording a selection snapshot when the primary
moves. Each value is the median of three interleaved process medians with
seven trials per process.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Undo 20 revisions | 32.714 ms | 5.033 ms |
| Redo 20 revisions | 31.405 ms | 4.614 ms |
| Advance the primary among 500 selections | 0.604 ms | 0.296 ms |
| Rotate the contents of 500 selections | 16.212 ms | 14.122 ms |

[History benchmark](tests/benchmarks/history.lua) ·
[Rotation benchmark](tests/benchmarks/rotations.lua)

The separate 11-trial Insert benchmark at 500 cursors measured median key
latency of 0.71 ms on stock Neovim 0.13, 37.29 ms before the migration,
4.08 ms in the previous wrapper, and 4.18 ms in the updated wrapper.
Median Escape latency in the two 0.13 wrappers was 48.93 ms and 47.18 ms.
[Editor benchmark](tests/benchmark.py)

### Selection preview rendering

`selection_preview.lua` owns the `Visual` highlights and secondary cursor
extmarks. The renderer scopes both namespaces to the focused window with
`nvim__ns_set()`, the experimental API that Neovim's `vim.hl` uses for
window-local highlights. This keeps both kinds of decoration out of the
other pane when two splits display the same buffer. The saved selection
and its tracking extmarks remain in the selection state. When advancing the
Neovim pin, recheck the scope API and run the same-buffer screen test.
[Preview renderer](lua/axelcool1234/helix/selection_preview.lua) ·
[Neovim namespace scoping](https://neovim.io/doc/user/api/#nvim__ns_set()) ·
[Screen regression](tests/selection_preview.lua)

The renderer reuses the line text for consecutive cursors on the same row.
It uses the cell's two byte boundaries for both the overlay text and
highlight span. A synthetic newline cursor uses the display width of the
prefix to place a blank cell. Native Insert cascades supply their own
secondary cursors, so the preview draws just the selection highlights during
those sessions. A seeded comparison matched the previous extmark payloads
across 768 fixtures with tabs, Unicode clusters, EOF cells, and native
cursor suppression.

Primary rotation reuses the view's tracking marks while the changedtick,
`endofline`, and tracker order stay current. It moves the native window
cursor to the new primary. The preview looks up the secondary extmark at
that byte position with a one-result limit, then moves its ID to the former
primary. This leaves the range highlights and other cursor marks intact.
With 500 selections on one line, one primary advance used one extmark
write, down from 1,499.
[State](lua/axelcool1234/helix/state.lua) ·
[Preview renderer](lua/axelcool1234/helix/selection_preview.lua) ·
[Neovim extmark lookup](https://neovim.io/doc/user/api/#nvim_buf_get_extmarks()) ·
[Neovim extmark update](https://neovim.io/doc/user/api/#nvim_buf_set_extmark())

Text edits and final-newline changes can remap or merge ranges, so a primary
change after either installs a fresh tracker. Existing virtual newline or
NUL overlays use the full redraw so their display width or escape text is
computed from the current options. The screen test covers retained highlight
IDs, scoped cursor marks, and the redraw after a display option changes.
[Screen regression](tests/selection_preview.lua) ·
[Tracking tests](tests/selection_model.lua)

In the selection-state benchmark, five preview refreshes with 500 ranges
on one line took 76.75 ms in the preceding wrapper and 13.72 ms in the
updated wrapper. These are the middle results of three seven-trial medians.
The refresh fixture uses the existing tracked selection, so it measures
rebuilding the decorations without publishing a new selection.
[Selection-state benchmark](tests/benchmarks/selection_state.lua)

At 500 Insert cursors, the separate 11-trial benchmark measured median key
latency of 0.71 ms on stock 0.13, 37.65 ms on the pre-migration wrapper,
4.21 ms on the preceding 0.13 wrapper, and 4.08 ms on the updated wrapper.
[Editor benchmark](tests/benchmark.py)

### Jump and formatting comparisons

Jump commands capture the source selection once and compare it with the
resolved live selection after the motion. Matching directed boundaries on
ordinary ranges can be compared without converting them to cells. A range
with different boundaries or visual endpoints still uses the projected
anchor and cursor cells, and preferred columns participate in both paths.
The same check can require the actual window cursor to match for LSP
formatting replies. A seeded probe compared 12,000 range pairs with the
cell-based implementation, including final-newline changes.
[Range comparison](lua/axelcool1234/helix/range.lua) ·
[Jump commands](lua/axelcool1234/helix/jump_commands.lua)

With 500 ranges, 100 equality comparisons took 64.06 ms in the preceding
wrapper and 1.69 ms in the updated wrapper. The mapped `g|` workload at 500
selections took 18.01 ms and 13.32 ms. The figures are the middle results of
three seven-trial medians per build. Neovim's `|` moves to a screen column.
The Helix mapping counts graphemes, preserves anchors in Select mode, and
reaches the logical line ending when the count exceeds the line length.
[Selection-state benchmark](tests/benchmarks/selection_state.lua) ·
[Neovim screen-column motion](https://neovim.io/doc/user/motion/#bar)

In the separate 11-trial, 500-cursor Insert benchmark, median key latency
was 0.70 ms on stock 0.13, 38.76 ms on the pre-migration wrapper, 4.42 ms on
the preceding 0.13 wrapper, and 4.36 ms on the updated wrapper.
[Editor benchmark](tests/benchmark.py)

Run `--family jumplist-motions --cases 40` with seeds `47021` and `81739`
for file and line jumps, repeated column jumps, and backward and forward
history. The 80 cases matched Helix at every replayed step. The fixtures
cover tabs, wide and combining graphemes, LF and CRLF, and Select mode.
[Differential fuzzer](tests/differential/fuzz.py)

The Helix differential runs matched 208 cases across `search` (seed
`59128`), `multicursor` (`76493`), `jumplist` (`74281`), and
`motion-repeat` (`28244`).
[Differential fuzzer](tests/differential/fuzz.py)

Run [the selection-state benchmark](tests/benchmarks/selection_state.lua)
with either wrapper using
`nvim --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/selection_state.lua`.
These are seven-trial medians with 500 selections.

| Workload | Previous 0.13 wrapper | Updated wrapper |
| --- | ---: | ---: |
| 100 full selection reads | 149.23 ms | 25.54 ms |
| 100 primary-range reads | 163.32 ms | 0.12 ms |
| Native edit and first read | 1.29 ms | 1.58 ms |
| Five mapped word motions | 74.06 ms | 53.78 ms |

In the separate 11-trial editor benchmark at 500 cursors, median Insert
key latency was 0.69 ms on stock 0.13, 37.58 ms on the pre-migration
wrapper, 3.59 ms on the preceding wrapper, and 4.00 ms with this change.
Median Escape latency for the two 0.13 wrappers was 57.86 ms and 54.29 ms.
A separate probe collected Lua garbage and paused the collector before
typing. Median key latency was 3.45 ms for the preceding wrapper and
3.41 ms for this change in that probe.
[Editor benchmark](tests/benchmark.py)

### Selection commands

`selection_commands.lua` applies selection-only mappings to the current
view. It copies the full preview once when changing direction, collapsing,
trimming, or splitting selections. Commands that change several ranges publish
through `state.set_preview_selection()` so rendering, the primary cursor,
and undo snapshots share the same selection. `;` also resets Neovim's desired
column from the primary cursor's current display column.

`,` uses the cached primary range, clears the preview, and leaves the cursor
on the primary range's cursor cell. The primary-only yank uses the same
cached range and keeps the selection. Both copy just the primary on a cache
hit. An external edit can still require resolving all extmarks before the
next read because the edit can merge ranges and change which range is primary.
[Selection commands](lua/axelcool1234/helix/selection_commands.lua) ·
[Selection state](lua/axelcool1234/helix/state.lua) ·
[Yank implementation](lua/axelcool1234/helix/selection_edit.lua)

`4)` advances one step with three selections. `4(` makes a single full
backward cycle and leaves the primary in place, matching Helix's saturating
backward count. The `selection-commands` differential family compares anchors,
heads, cursors, primary index, mode, and buffer contents after direction
changes, collapse, removal, and rotation. It includes LF and CRLF fixtures,
files with and without a final newline, and selections created both by
regex and by splitting on lines. Run `--family selection-commands --cases 96`
with seeds `83213` and `48327` to repeat the 192 matching cases.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Rotation regression](tests/motion.lua)

With 500 active selections, 100 primary-only yanks took 21.09 ms in the
preceding wrapper and 0.23 ms in this one. The benchmark uses a named register
and suppresses the yank message to time the selection read and register write.
The figures are the middle result of three seven-trial medians per build.
[Selection-state benchmark](tests/benchmarks/selection_state.lua)

The 11-trial [editor benchmark](tests/benchmark.py) measured these medians
at 500 cursors. Entry and Escape include the wrapper's selection setup and
restoration work.

| Build | Enter Insert | Type a key | Escape |
| --- | ---: | ---: | ---: |
| Stock 0.13 | 4.49 ms | 0.69 ms | 8.10 ms |
| Pre-migration 0.12.6 | 100.20 ms | 37.26 ms | 53.68 ms |
| Previous 0.13 wrapper | 28.95 ms | 3.96 ms | 49.57 ms |
| Updated 0.13 wrapper | 29.02 ms | 3.95 ms | 49.70 ms |

### Adjacent replacement selections

For `r` and `R`, touching spans share one native extmark anchor. Every
range in that run is resolved from the anchor after the edits. Helix keeps
an interior start at its Unicode scalar index when the run's scalar count
stays equal. A length-changing run moves interior starts to the end.
Interior ends move to the start in both cases. Replacement rows have
cached scalar offsets so `vim.list.bisect()` can locate a row in multiline
text. CRLF counts as two scalars in Helix and maps to one logical newline
cell in Neovim. An endpoint within CRLF rounds to the appropriate edge
of that cell. The buffer applies the original edits individually, preserving
native extmark movement elsewhere in the buffer.
[Replacement selection mapping](lua/axelcool1234/helix/replacement_selection.lua)

Run `--family adjacent-replace --cases 90 --seed 42671` for touching
replacements with wide characters, combining marks, yanked text, rotated
primaries, and history navigation. Seeds 42671 and 91473 matched Helix
in all 180 cases. The previous wrapper differed in 46 of 90 cases for
seed 42671.
The `r` mapping distinguishes the two result ranges when replacing
adjacent `a` and `b` with `界`. The `multiline-replace` family exercises
line-break replacements and yanks, source spans across rows, logical EOF,
and undo and redo. Seeds 62579 and 87511 matched Helix in all 192 cases.
The previous wrapper differed in 69 of 96 cases for seed 62579. Explicit
insertion points and ranges with separate visual endpoints use the
general transaction tracker.
[Differential fuzzer](tests/differential/fuzz.py)

### Grapheme offset lookup

`grapheme.lua` keeps string-only coordinate logic behind the existing
`position.lua` adapters. It caches the last grapheme count and the queried
offsets of one immutable string of at least 128 bytes. A successful
`byteidx()` lookup can also supply the inverse column at that boundary.
`charidx()` resolves other byte offsets, including positions inside a
grapheme. Display calculations use the same offsets to measure prefixes
with `strdisplaywidth()`. The randomized grapheme suite compares offsets
and prefix widths with Neovim's native results across 240 strings, including
combining marks, emoji, Hangul, and malformed UTF-8.
[Grapheme helpers](lua/axelcool1234/helix/grapheme.lua) ·
[Grapheme fuzzer](tests/grapheme.lua) ·
[Neovim byte offsets](https://neovim.io/doc/user/vimfn/#byteidx())

`nvim_buf_get_lines()` returns embedded NUL bytes verbatim. Vimscript string
functions receive such Lua arguments as Blobs, and `vim.str_utf_pos()` stops
at the first NUL. For native offset and display-width queries, `grapheme.lua`
uses the one-byte NL representation that Vimscript's `getline()` already
uses for NUL inside a buffer line. Slices and edits retain the original
bytes. `strdisplaywidth()` follows tab stops and display settings.
`nvim_strwidth()` counts tabs as one cell and stops at NUL on the pinned
build. Secondary cursor previews use `strtrans()` to match the buffer's NUL
display under both the default `display` setting and `display=uhex`. Word
motions treat NUL as a symbol, and case mappings convert the text on either
side of it. The `*` mapping writes a `%x00` atom for literal buffer search.
Adjacent replacements use the same offset adapter to count every Unicode
scalar in the new text, including NUL. Regex selection can use Neovim's
buffer matchers when the pattern and selection are confined to individual rows.
[Neovim buffer lines](https://neovim.io/doc/user/api/#nvim_buf_get_lines()) ·
[Neovim string representation](https://neovim.io/doc/user/api/#api-string) ·
[Neovim scalar offsets](https://neovim.io/doc/user/lua/#vim.str_utf_pos()) ·
[Neovim string width](https://neovim.io/doc/user/api/#nvim_strwidth()) ·
[Neovim character display](https://neovim.io/doc/user/vimfn/#strtrans())

Run `--family nul-lines --cases 72 --seed 93051` to compare horizontal
and word motions, vertical cloning, replacement and case edits with undo
and redo, and literal search with Helix. The fixtures mix NUL with combining
marks, wide characters, emoji, LF, and CRLF. Seeds 93051 and 17989 matched
across all 144 cases. In the adjacent replacement replay,
`2g|yjghxs[ABC]<ret>R` on `a\0b\nABCZ\n` replaces `ABC` with
three NULs and leaves two selections, with their cursors on the first and
third replacements.
[Differential fuzzer](tests/differential/fuzz.py)

Word motions still differ for some combining marks. On `\u0301\x01`, `w`
selects both cells in Helix and just the control character in the wrapper.
The preceding wrapper produces the same difference on this fixture.

The 11-trial editor benchmark measured these medians for a 500-cursor
Insert session on the same machine.

| Build | Enter Insert | Type a key | Escape |
| --- | ---: | ---: | ---: |
| Stock 0.13 | 4.74 ms | 0.70 ms | 8.10 ms |
| Pre-migration 0.12.6 | 100.41 ms | 37.70 ms | 55.61 ms |
| Previous 0.13 wrapper | 30.59 ms | 4.03 ms | 50.64 ms |
| Updated 0.13 wrapper | 30.48 ms | 4.05 ms | 49.69 ms |

The same run measured 88.57 ms to start the updated wrapper with an empty
buffer and warm bytecode cache, compared with 87.55 ms for the preceding
wrapper, 160.17 ms before the native migration, and 10.13 ms for stock 0.13.
[Editor benchmark](tests/benchmark.py)

Five mapped word motions across 500 selections took 54.06 ms in the preceding
wrapper and 51.64 ms in the updated wrapper. Five preview refreshes on one
line took 13.22 ms and 13.24 ms. The observed trial ranges overlapped for
both workloads. An isolated repeat of the long Unicode display-column fixture
measured 0.774 ms and 0.791 ms per lookup across seven interleaved runs per
build.
[Selection-state benchmark](tests/benchmarks/selection_state.lua) ·
[Motion benchmark](tests/benchmarks/motion.lua)

### Insert targets and line boundaries

`insert.lua` starts the Insert session. `insert_preview.lua` prepares
selection-relative `i` and `a` targets and the corresponding undo snapshots.
`I` and `A` plan one target per active cursor row and keep the primary on
its original row. Empty-row indents are prepared in one transaction, then
joined to Neovim's native Insert session. For variable tab stops the planner
uses `strdisplaywidth()` to measure a tab at its current column.
[Insert session](lua/axelcool1234/helix/insert.lua) ·
[Insert selection planning](lua/axelcool1234/helix/insert_preview.lua) ·
[Neovim display width](https://neovim.io/doc/user/vimfn/#strdisplaywidth())

If an `I` or `A` target lies after the final newline, the planner makes
that row physical so Neovim can edit it. Undo restores the original logical
EOF row, and redo restores both the inserted text and final-newline state.
Escaping an untouched EOF target restores the original bytes and clean-buffer
state, then backs out of the temporary undo step. That step can still appear
as a redo branch with identical text.

Run `--family line-boundary-insert --cases 66 --seed 29339` for same-row
targets, distinct rows, Unicode, LF and CRLF, EOF insertion, and undo and redo.
Seeds 29339 and 61827 matched Helix in all 132 cases.
The `i` and `a` planner also matched the previous wrapper's targets,
primary selections, and undo snapshots in 12,000 randomized comparisons.
[Differential fuzzer](tests/differential/fuzz.py)

### Selection case and numeric edits

`case.lua` owns the case mappings' selection and undo lifecycle. Toggle
uses `vim.str_utf_pos()` to find all codepoint boundaries in one native
pass. Helix toggles each scalar independently, which matters for cased
combining marks such as U+0345. The selection model still uses grapheme
boundaries. The toggle caches conversions for repeated codepoints within
each range. Iterating with `strcharpart()` rescans string prefixes, and
splitting on `\zs` uses the regex engine's character boundaries. All three
case commands leave Select mode, including when the selected text already
has the requested case. A case expansion under a single cursor keeps the
whole result selected.
[Case mappings](lua/axelcool1234/helix/case.lua) ·
[Neovim UTF-8 offsets](https://neovim.io/doc/user/lua/#vim.str_utf_pos())

Case conversion and increment/decrement share a transaction planner. It
tracks the full selection and skips byte-identical replacements, so
unchanged selections shift with nearby edits and marks inside them keep
their relative positions. With the `#` register, a skipped range still
counts toward the next range's increment. Keep the mixed-selection and
extmark regression tests when changing the planner.
[Transaction planner](lua/axelcool1234/helix/transaction.lua) ·
[Editing tests](tests/motion.lua)

`integer.lua` owns `Ctrl-A` and `Ctrl-X`. It parses the entire selection.
Plain signed decimals of up to 15 bytes use LuaJIT arithmetic when the edit
amount is below 10^15 in magnitude, keeping the sum exact. The digit-based
path handles larger decimals, radix prefixes, and
digit separators. A carry across adjacent separators preserves the existing
underscores and skips repeating the zero-width group. Neovim's native
commands scan for numbers within the selected text. They use `nrformats`
and apply 64-bit limits and different hexadecimal casing rules.
[Integer mappings](lua/axelcool1234/helix/integer.lua) ·
[Neovim increment and decrement](https://neovim.io/doc/user/change/#CTRL-A)

Like Helix, a recognized integer edit makes the resulting ranges forward
and exits Select mode, including when an unsigned decrement clamps at zero.
Byte-identical results skip buffer writes, preserving existing extmarks.
`--family integers` exercises mixed bases, explicit signs, values beyond
LuaJIT's exact integer range, `"#` counts, backward selections, and undo
and redo. Seeds `73691` and `72051` matched Helix in 128 cases with
`--cases 64` per seed. Helix also accepts date and time selections. This
fixture covers integer selections.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Integer model tests](tests/selection_model.lua)

In `nvim --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/integer.lua`,
10,000 decimal increments took 8.66 ms before and 1.35 ms after. The mapped
increment at 500 selections took 14.02 ms and 13.57 ms. These are the middle
results of three 11-trial medians per wrapper. The mapped workload also
measures the buffer transaction and preview refresh.
[Integer benchmark](tests/benchmarks/integer.lua)

In the separate 11-trial, 500-cursor Insert benchmark, median key latency
was 0.71 ms on stock 0.13, 38.29 ms on the pre-migration wrapper, 4.34 ms
on the preceding 0.13 wrapper, and 3.93 ms on the updated wrapper. Median
Escape latency for the two configured 0.13 builds was 50.31 ms and 50.56 ms.
[Editor benchmark](tests/benchmark.py)

Run `--family selection-case --cases 54 --seed 9147` for single cells,
whole-buffer selections, and reversed multicursor selections with a rotated
primary. The generated cases cover Select mode, case expansions, combining
marks, unchanged spans, LF and CRLF, undo, and redo. Seeds 9147 and 96121
matched Helix in all 108 cases. Neovim's case tables still differ from
Rust's full-string Unicode mappings. For example, Helix
lowercases `aΣ` to `aς`, where Neovim produces `aσ`. Adjacent ranges can
also coalesce differently after a length-changing edit. For example,
selecting `a|ß|c` in `aßc` and uppercasing yields `ASSC` in both editors,
with Helix retaining an additional empty EOF range.
[Differential fuzzer](tests/differential/fuzz.py)

### Selection replacement

`replace.lua` handles `r` and `R` through a shared transaction and undo
scope. `r` interprets Enter as a line break and Tab as a tab. Other special
keys cancel the prompt and preserve the selection and mode. `r` skips
empty spans. `R` uses the paste module's register expansion and
normalizes line endings before writing. A zero-width regex match
can serve as an insertion target for `R`.
[Replace commands](lua/axelcool1234/helix/replace.lua)

A same-row range already has its two grapheme indices, so `r` obtains
the width by subtraction. A multiline range counts complete intervening
rows with `strchars()` and adds their logical newlines, including a
selected final LF. The position module keeps the count for the last
string passed to it. Keys are immutable text, so repeated clamping and
tracking on one row reuse the count while edited text gets a fresh count.
[Range model](lua/axelcool1234/helix/range.lua) ·
[Neovim strchars()](https://neovim.io/doc/user/vimfn/#strchars())

Run `--family replace --cases 90 --seed 52361` for Unicode characters,
Tab, Enter, and cancellation, plus register replacement with counts,
reversed selections, a rotated primary, LF and CRLF, and undo and redo.
Seeds 52361 and 84449 matched Helix in all 180 cases. The generated
empty spans come from the logical EOF row so both editors start with the
same range. The Lua tests also exercise the wrapper's empty leading
range from regex splitting. In a separate model probe, counting from
boundaries matched Neovim's count of the extracted text across 12,000
randomized ranges.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Replacement regression tests](tests/parity.lua)

### Yank, delete, and change

`selection_edit.lua` shares register handling for `y`, `d`, and `c`.
Delete and change resolve an active preview once and share the same
transaction and cursor-collapse path. A lone cursor uses structured
`:normal!` for text deletes and a transaction for logical newline cells.
Change joins its deletion to the native Insert session so undo restores
the whole edit and its original selection. The `edits` and `multicursor`
fuzzer families exercise these commands.
[Selection edits](lua/axelcool1234/helix/selection_edit.lua) ·
[Differential fuzzer](tests/differential/fuzz.py)

### Register prefixes

`registers.lua` owns prompted and mapped register selection, the statusline
indicator, and the WhichKey entries. Neovim's `vim.on_key()` sees the
next mapped key before the command can take its register, so the prefix
cleanup is scheduled. That cleanup checks the identity of its selection
before clearing. A buffered sequence such as `"ay"b` can therefore leave
`b` active for the next separately typed command. The identity check also
handles consecutive prefixes for the same register.
[Registers](lua/axelcool1234/helix/registers.lua) ·
[Neovim input listener](https://neovim.io/doc/user/lua/#vim.on_key())

Run `--family registers --cases 96 --seed 7719` to compare a buffered
prefix followed by a separately delivered paste against Helix. The replay
marker `<replay-flush>` drains scheduled Neovim callbacks between input
batches. The Helix replay receives the same keys in sequence. Fixtures
vary the register names, paste direction, graphemes, and line endings.
Seeds `7719` and `38257` matched across 192 cases.
[Differential fuzzer](tests/differential/fuzz.py)

### File targets

`file_targets.lua` owns the `gf` mapping's target detection and dispatch.
For a single cell it scans up to 1,000 bytes on either side of the cursor
with a precompiled `vim.regex()`. The scan rounds its limits to UTF-8
boundaries and accepts a path touching an adjacent quote or bracket.
This bounds the work on long lines and lets the native regex match
repeated directory components. Explicit spans are trimmed and opened in
selection order. Path detection uses Neovim's keyword class for
non-ASCII characters. Its boundaries can differ from Helix's Unicode word
class. For example, an explicit selection opens `Kinder.txt` in Neovim
when automatic detection misses its leading Kelvin sign.
[File targets](lua/axelcool1234/helix/file_targets.lua) ·
[Neovim regex API](https://neovim.io/doc/user/lua/#regex:match_line())

Relative targets resolve against the source buffer's directory, including
when earlier selections have already opened another buffer.
`vim.fs.abspath()` and `vim.fs.normalize()` handle path resolution.
Structured `:edit` with filename and bar expansion disabled keeps resolved
filenames literal, including names beginning with `%`. A successful file
open commits one jumplist entry. The directory picker and `vim.ui.open()`
handle directories and URLs respectively.
[Neovim filesystem API](https://neovim.io/doc/user/lua/#vim.fs.abspath()) ·
[Opening files programmatically](https://neovim.io/doc/user/editing/#open-file)

Run `--family file-targets --cases 48 --seed 18523` for nested relative
paths, Unicode names and surrounding text, cursor positions on delimiters,
long lines, explicit selections, and multiple targets with a rotated
primary. The replays check the destination's unique contents in both
editors. Seeds 18523 and 72139 matched Helix in all 96 cases. The previous
wrapper differed in 17 cases and returned no usable snapshot in two. Lua
tests also cover braced environment variables, URL dispatch, and the
jumplist checkpoint.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Motion tests](tests/motion.lua)

### Jumplist tracking

Jumps have their own extmark namespace, shared across window views. Each
cleanup pass reads the live IDs once per buffer and checks that every range
mark and any separate visual endpoints still exist. The ID set lasts only
for that pass, so the next command sees marks lost to a buffer unload or
explicit deletion. Navigation resolves the target selection at its current
buffer coordinates. The picker resolves all visible entries to report their
positions and selection counts after edits. If a saved span's endpoints
collapse after deletion, the restored range covers the next grapheme, as in
Helix. It can still be empty at EOF or when the original range was an insertion
point. Pruning entries and closing views release their references. The final
reference deletes the native marks. Keep the missing-visual-mark and deletion
tests when changing the tracker.
The caller can pass the captured selection directly. The jumplist copies it
for deduplication. Jumplist trackers keep only native extmark IDs and
range metadata after placement. A missing mark invalidates the jump.
Neovim supplies an end position for ranged marks, which lets restoration
distinguish a collapsed saved span from an original insertion point.
Trackers used around editor commands and formatting retain a fallback range.
[Jumplist](lua/axelcool1234/helix/jumplist.lua) ·
[Jumplist tests](tests/jumplist.lua) ·
[Neovim extmark API](https://neovim.io/doc/user/api/#nvim_buf_get_extmark_by_id())

For a replacement that exactly covers a saved range, the range follows the
new text and keeps its direction. Neovim 0.13 sends `on_bytes` before moving
extmarks, which lets the jumplist query for a mark at the old start and
verify its old end. The repair repositions that same mark after the splice.
The normal inside gravity resumes for subsequent inserts at either edge.
Plain insertions and deletions skip the query when no repair is pending.

The tracker carries a pending repair through any additional byte splices
before `on_lines`. It checks the positions that native gravity would have
produced before applying a repair. Undo can restore saved positions after
an inverse splice, and redo can replay the repaired start independently of
the end. The check recognizes that partial redo state and leaves unrelated
undo positions alone. Navigation also flushes pending repairs because native
undo and redo can send their line notification before replaying extmarks.
[Replacement tracking](lua/axelcool1234/helix/jump_replacements.lua) ·
[Neovim buffer updates](https://neovim.io/doc/user/api/#nvim_buf_attach())

With 200 saved jumps of 24 ranges each, an unrelated text insertion
measured 0.001 ms in both wrappers at the fixture's reporting precision.
A replacement matching the saved ranges on one row measured 0.001 ms
before the repair and 0.055 ms with it. Each result is the median of three
interleaved process medians with 101 edits per process.
[Jumplist benchmark](tests/benchmarks/jumplist.lua)

The separate 11-trial, 500-cursor Insert benchmark measured 0.70 ms per key
in stock 0.13, 38.22 ms before the migration, 4.12 ms in the previous wrapper,
and 4.13 ms with the replacement repair.
[Editor benchmark](tests/benchmark.py)

With 200 saved jumps of 24 ranges each, retained Lua heap fell from
3,288 KiB to 970 KiB. In the same three-process comparison, median list
latency changed from 14.75 ms to 15.39 ms. The heap measurement runs a Lua
collection before and after populating the list and excludes native
extmark storage.
[Jumplist benchmark](tests/benchmarks/jumplist.lua)

Splitting a view copies the jumplist order and navigation index. When a
saved jump's `changedtick` and `endofline` still match the buffer, both views
share its native extmarks. An edit before the split can collapse or merge
ranges, so the new view resolves that entry and tracks the resulting selection
with fresh marks. Checking `endofline` also catches changes to the logical EOF
boundary that happen without a changedtick update. After the split, each view
can branch, prune, or close independently. A missing shared mark invalidates
that entry in every view that references it.
[Jumplist implementation](lua/axelcool1234/helix/jumplist.lua) ·
[Changedtick API](https://neovim.io/doc/user/api/#nvim_buf_get_changedtick())

The jumplist fixture also measures cloning an unchanged 200-entry list into
a fresh view. With one range per entry, clone time fell from 1.53 ms to
0.04 ms. With 24 ranges per entry, it fell from 29.17 ms to 0.62 ms. These
are the middle results of three seven-trial medians per build. Closing the
test clone happens outside the timer.
[Jumplist benchmark](tests/benchmarks/jumplist.lua)

In a separate 11-trial Insert benchmark at 500 cursors, median key latency
was 0.72 ms on stock 0.13, 39.47 ms on the pre-migration wrapper, 4.13 ms
on the preceding 0.13 wrapper, and 4.34 ms on the updated wrapper. A paired
rerun of the two configured 0.13 builds measured 4.14 ms and 4.27 ms per key.
[Editor benchmark](tests/benchmark.py)

`window.lua` coordinates the split and copies remembered selections for
inactive buffers. The active selection is restored directly in the new view.
The structured `:split` and `:vsplit` commands keep Ex's event order. In a
stock 0.13 probe, `nvim_open_win()` with a top-level split produced the same
layout and cursor position, and fired `WinNew` before `WinLeave`. The Ex
commands fired `WinLeave` before `WinNew`.
[Window commands](lua/axelcool1234/helix/window.lua) ·
[Neovim window API](https://neovim.io/doc/user/api/#nvim_open_win())

Use `--family jumplist-splits --cases 32` to replay both split directions,
including splits made while browsing backward, splits after an edit, and
closing the source window. Each replay compares text and directed selections
after every action. Seeds `90091` and `71961` matched Helix in 64 cases.
An additional seeded probe matched the preceding wrapper across 10,240
operations, including branch truncation, view removal, buffer edits, and
final-newline changes. The regular `jumplist` and `buffer-navigation`
families cover jump motions and the buffer history used by `ga` and `gm`.
[Differential fuzzer](tests/differential/fuzz.py)

For the compact tracker change, the 500-cursor Insert benchmark measured
0.71 ms per key on stock 0.13, 37.41 ms on the pre-migration wrapper,
3.98 ms on the preceding wrapper,
and 4.16 ms with this change. The five-motion benchmark measured 59.72 ms
and 59.99 ms on the two wrapper builds. Applying the compact tracker to
active selections in an earlier trial slowed those motions, so compact
tracking is scoped to saved jumps.
[Selection state benchmark](tests/benchmarks/selection_state.lua) ·
[Editor benchmark](tests/benchmark.py)

### Buffer navigation

`buffer_navigation.lua` owns `ga` and `gm`. The former uses Neovim's
alternate buffer. For `gm`, each window keeps the two most recently edited
buffers it replaced. The configured horizontal and vertical split commands
copy this history, then record edits independently in each view. Moving
focus across windows leaves both histories alone. Repeated `gm` can switch
between two edited buffers by skipping the current one.
[Buffer navigation](lua/axelcool1234/helix/buffer_navigation.lua)

The first `nvim_buf_attach()` line-change callback marks the buffer as
edited and removes itself. A buffer switch within the view consumes the
flag and rearms the listener. The flag is shared between windows showing
the same buffer. The callback records edits synchronously even when a
buffer switch is queued immediately after the edit.
[Neovim buffer attachment](https://neovim.io/doc/user/api/#nvim_buf_attach())

Run `--family buffer-navigation --cases 24 --seed 60583` for horizontal
and vertical splits, independent and shared-buffer history, alternate-buffer
round trips, and files edited again after leaving the two-entry history.
Seeds `60583` and `89411` matched Helix across 48 cases.
The benchmark alternates between two edited buffers with 100 mapped `gm`
commands and verifies both destinations. Median latency was 5.45 ms before
the change and 5.56 ms after it.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Buffer navigation benchmark](tests/benchmarks/buffer_navigation.lua)

In the separate 11-trial editor benchmark at 500 cursors, median Insert
key latency was 0.70 ms on stock 0.13, 37.83 ms before the multicursor
migration, 4.09 ms on the preceding wrapper, and 4.00 ms with this change.
[Editor benchmark](tests/benchmark.py)

### Git change motions

`changes.lua` reads `gitsigns.get_hunks()` once per command and uses
`vim.list.bisect()` to find the next start or previous end for each
selection. Counted `]g` and `[g` stop at the last available hunk in the
requested direction. A repeat keeps the original count, reuses the hunk
index, and normalizes selections after each step. `[G` and `]G` select one
forward range and preserve the remembered relative motion. `mig` and `mag`
use the same index to select the containing hunk and preserve the selection
direction. These commands resolve the preview once and share the diff across
all selections.

Gitsigns reports a deletion at the line above it. The wrapper selects the
first grapheme of the following line. A deletion after a terminal newline
lands on the empty logical EOF row. When the surviving final line lacks a
newline, the hunk covers that line, matching Helix's treatment of the
changed terminator. Backward extension retains the original anchor cell,
including when the previous hunk is immediately adjacent.

The wrapper uses Gitsigns' comparison base, which defaults to the Git index.
Helix compares to HEAD. The differential fixtures commit a baseline and
apply working-tree changes to compare the same diff in both editors. Run
`--family changes --cases 160 --seed 81735` for added, replaced, and deleted
lines, LF and CRLF files, repeat, textobjects, and multiple selections.
Seeds 81735 and 38693 matched across 320 repositories.
[Change motions](lua/axelcool1234/helix/changes.lua) ·
[Gitsigns public hunk API](https://github.com/lewis6991/gitsigns.nvim/blob/main/doc/gitsigns.txt)

[The hunk benchmark](tests/benchmarks/changes.lua) seeds completed diffs in
the Gitsigns cache and times the mapped commands, including hunk lookup and
selection rendering. For `]g` it also includes saving the jumplist entry.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| `]g`, one selection and 3,000 hunks | 4.29 ms | 3.21 ms |
| `]g`, 500 selections and 3,000 hunks | 23.14 ms | 16.55 ms |
| `mag`, 100 selections and 300 hunks | 65.84 ms | 1.62 ms |

### Picker locations

`picker_location.lua` converts quickfix-style byte coordinates to Helix
ranges. Neovim's LSP location converter supplies the byte positions for
UTF-8, UTF-16, and UTF-32 servers. Nonempty ranges expand to the graphemes they
intersect, and zero-width LSP targets remain insertion points. An end at the
start of the logical row after the terminal LF includes that LF. Quickfix
items with an omitted end column select the grapheme at the start column.
Selections from LSP locations face backward so the cursor rests at the start
of the symbol.
[Picker ranges](lua/axelcool1234/helix/picker_location.lua) ·
[408 LSP range comparisons](tests/picker_location.lua) ·
[Neovim LSP location converter](https://neovim.io/doc/user/lsp/#vim.lsp.util.locations_to_items())

### Range formatting

With one formatter and one selection, `=` sends a cancellable LSP request with
`vim.async` and converts the selection's physical byte range using
`vim.range:to_lsp()`. A one-second deadline cancels unanswered work. A newer
request or buffer wipe cancels an older task. Before applying a reply, the
editor checks the window, buffer version, mode, selection, and cursor. The
undo scope opens when the edits are applied, so one undo restores the original
text and Helix selection. Multiple formatters and macro playback keep the
ordered synchronous path. For LSP upgrades, test UTF-16 ranges, stale responses
after typing or moving, cancellation, and undo in
[motion.lua](tests/motion.lua).
The formatter owns pending tasks, takes its snapshot from the selection
state, and checks with the macro module whether replay is active. The buffer
wipe handler calls its cancellation entry point.
[Range formatter](lua/axelcool1234/helix/format.lua) ·
[Neovim async API](https://neovim.io/doc/user/lua-async/) ·
[Neovim range conversion](https://neovim.io/doc/user/lua/#vim.Range.to_lsp())

In a seven-trial embedded benchmark with a 250 ms simulated server response,
median command return fell from 252.25 ms to 0.39 ms. The edits arrived at
253.21 ms and 250.53 ms respectively. Measure command return and edit
completion separately when changing the request path.

### Counted horizontal motions

`h` and `l` share the position layer's signed cell-offset operation with
the single-step helpers. It spends the count using Neovim's grapheme counts
for the rows it crosses. Crossing from a newline cell to the next row costs
one step, including on an empty row. A single cursor without an active
selection moves directly through the position adapter.

With a final newline, normal-mode `l` now retains the logical EOF position in
the selection state, as Helix does. Neovim draws the real cursor at the end of
the last physical row. A subsequent `h` returns to the terminal newline cell
before moving back into the text. With an unterminated file, EOF is an empty
position on the final physical row.
[Position adapter](lua/axelcool1234/helix/position.lua) ·
[Horizontal mappings](lua/axelcool1234/helix/motion.lua) ·
[Neovim grapheme counts](https://neovim.io/doc/user/vimfn/#strchars())

Run `--family horizontal --cases 88 --seed 28861` for counted moves in
Normal and Select mode, backward ranges, multiple cursors, blank lines,
LF and CRLF, terminal newlines, Unicode clusters, and NUL. The Lua model
tests compare signed offsets with a flattened list of cells, including
the empty EOF position. Across seeds 28861, 48731, and 86012, 260 of 264
replays matched Helix, up from 236 in the preceding wrapper. The 24 newly
matching cases all crossed a terminal newline. The four remaining cases
produce the same Neovim snapshots as before.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Selection model tests](tests/selection_model.lua)

Use `--keep-going --no-minimize --save-replays DIR` to capture the remaining
mismatches without reducing the long fixtures. In seed 48731 case 79, Helix
returns byte 568 for both `118l` and `119l`. Both wrapper builds advance from
byte 568 to 576. Truncating that fixture to 700 UTF-8 bytes, with any partial
character dropped, makes the two motions match in both editors.

The mapped-motion benchmarks measure these times. Each value is the middle
result of three seven-trial medians, with 101 trials for the single key.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| `l` on a long Unicode line | 0.022 ms | 0.009 ms |
| `6000l` across composed cells | 6.55 ms | 0.31 ms |
| `6000h` across composed cells | 3.50 ms | 0.32 ms |
| `3000l` across 2,000 rows | 2.17 ms | 0.78 ms |
| `401l` across 500 selections | 126.25 ms | 8.33 ms |

In the separate 11-trial Insert benchmark at 500 cursors, median key latency
was 0.69 ms on stock 0.13, 37.35 ms before the native multicursor migration,
3.99 ms in the preceding wrapper, and 3.97 ms in the updated wrapper.
[Motion benchmark](tests/benchmarks/motion.lua) ·
[Selection-state benchmark](tests/benchmarks/selection_state.lua) ·
[Editor benchmark](tests/benchmark.py)

### Word motions

`word.lua` owns the scan and boundary rules for `w`, `e`, `b`, `W`, `E`,
and `B`. One command reuses the current line across adjacent cells and
classifies each distinct grapheme once. The position helpers still handle
steps at line breaks and logical EOF. `motion.lua` applies the resulting
bounds to each selection and publishes the updated preview.
[Word motions](lua/axelcool1234/helix/word.lua) ·
[Position helpers](lua/axelcool1234/helix/position.lua)

The reader in `grapheme.lua` slices single-byte cells directly. For longer
scans it indexes blocks of up to 128 graphemes after 16 reads on a line with
at least 64 cells and 128 bytes. It uses `byteidx()` to find the block's
start when it needs to seek. When scanning forward, `strpart()` reads the
next block from the preceding endpoint and saves the new endpoint in the
shared offset cache. `vim.str_utf_pos()` supplies byte offsets within a block
when each cell holds one scalar. For composed cells, `strpart()` reads each
grapheme from an already known byte offset.
[Grapheme reader](lua/axelcool1234/helix/grapheme.lua) ·
[Neovim scalar offsets](https://neovim.io/doc/user/lua/#vim.str_utf_pos()) ·
[Neovim grapheme slices](https://neovim.io/doc/user/vimfn/#strpart())

Run `--family word-spans --cases 64 --seed 65813` to compare long scans,
counts, selection extension, and multiple cursors with Helix. Seeds 65813
and 32417 matched in all 128 cases. A separate 144-case replay of mixed
Unicode, NUL, control characters, and CRLF matched the previous wrapper
exactly. Both wrappers differed from Helix on 63 of those cases. The Lua
grapheme suite also checks the reader against `byteidx()` in both directions.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Grapheme tests](tests/grapheme.lua)

The motion benchmark times scanning and range construction. The 500-selection
benchmark exercises the mapped keys and includes preview updates. Each value
is the middle result of three seven-trial medians.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Short word on a long line | 0.055 ms | 0.052 ms |
| Forward across 6,000 ASCII cells | 44.04 ms | 0.34 ms |
| Forward across 6,000 composed cells | 248.07 ms | 2.45 ms |
| Backward across 6,000 Unicode cells | 258.34 ms | 1.95 ms |
| Five mapped motions across 500 selections | 50.43 ms | 46.43 ms |

On a line of 60,000 `é` graphemes, the block reader prototype used `byteidx()`
for both boundaries and took 205.25 ms after evicting the cached offsets.
Advancing with `strpart()` brought that to 26.48 ms. With offsets retained,
the same scan took 22.47 ms in the prototype and 23.49 ms in the final build.

In the 11-trial editor benchmark at 500 cursors, median Insert key latency
was 0.70 ms on stock 0.13, 37.89 ms before the native multicursor migration,
and 4.09 ms in both the previous and updated wrappers.
[Motion benchmark](tests/benchmarks/motion.lua) ·
[Selection-state benchmark](tests/benchmarks/selection_state.lua) ·
[Editor benchmark](tests/benchmark.py)

### Word textobjects

`miw`, `maw`, `miW`, and `maW` use the same Neovim-backed grapheme
reader as word motions. A command reuses the reader and last scanned word
on each visited row, so several selections inside one word can share its
boundaries. It also caches character classes across the command. The next
command reads the current buffer.
[Word textobjects](lua/axelcool1234/helix/word_object.lua) ·
[Grapheme reader](lua/axelcool1234/helix/grapheme.lua) ·
[Neovim character classes](https://neovim.io/doc/user/vimfn/#charclass())

The around objects use an LPeg matcher for Helix's horizontal padding.
Ogham space separates words and is excluded from that padding. Format
characters such as zero-width space can remain inside a WORD. The scanner
includes the whole boundary grapheme when its leading space matches. An empty
cursor at the end of an unterminated line can select the preceding word, and
Select mode preserves backward ranges.
[Neovim LPeg](https://neovim.io/doc/user/lua/#vim.lpeg.match())

A stock `viW` probe on `alpha\u200bbeta` selected `alpha`. Helix's
`miW` selected the full string, including the zero-width space.

The match module still handles the wrapper's advance-to-next-word repeat.
For `maw Alt-.` on `alpha beta gamma`, the wrapper selects `beta ` and
the pinned Helix replay collapses to the space after `alpha`.
[Match and repeat](lua/axelcool1234/helix/match.lua)

Run `--family word-objects --cases 64 --seed 28614` to compare the mapped
objects with Helix. The fixtures include long words, several ranges in
one word, backward Select mode, control bytes, Unicode spacing, and logical
EOF. Seeds 28614 and 70931 matched across all 128 cases. The previous wrapper
differed in 25 of the 64 cases with seed 28614.
[Differential fuzzer](tests/differential/fuzz.py)

The benchmark times the actual `miw` mapping after cursor setup. The
120-cursor fixture puts every selection inside the same word and checks
that they merge into the full word. Each value is the median of three
interleaved process medians with seven trials each.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| One cursor in a short word | 0.307 ms | 0.280 ms |
| One cursor in 6,000 composed graphemes | 239.884 ms | 2.745 ms |
| 120 cursors inside a 2,400-character word | 1,701.250 ms | 1.372 ms |

[Word textobject benchmark](tests/benchmarks/word_objects.lua)

The separate Insert benchmark interleaved 11 trials per build at 500
cursors.

| Build | Median per key | p95 per key | Median Escape |
| --- | ---: | ---: | ---: |
| Stock Neovim 0.13 | 0.70 ms | 0.87 ms | 8.25 ms |
| Pre-migration wrapper | 36.43 ms | 41.69 ms | 54.52 ms |
| Previous wrapper | 4.13 ms | 6.55 ms | 48.53 ms |
| Updated wrapper | 4.09 ms | 6.78 ms | 48.35 ms |

[Editor benchmark](tests/benchmark.py)

### Character find and display columns

`find_char.lua` owns the prompted `f`, `F`, `t`, and `T` mappings
and their repeat callbacks. A find counts Unicode scalars with a literal
byte scan. The final match is converted through Neovim's grapheme lookup,
so the cursor and selection still cover complete cells. For example,
`2fe` in `x é\n\te e\n` counts the base `e` on the first line and
lands on the first unaccented `e`.

The backward scan reverses the needle and row bytes. A 128-slot cache
shares row text across selections during the command. Till excludes the
adjacent scalar at the start of the scan and steps one scalar from the
match toward the starting cell before projecting it to a grapheme.
Return searches logical newline cells by row. Both repeat directions
reuse the same search.
[Character find](lua/axelcool1234/helix/find_char.lua) ·
[Neovim byte-to-character lookup](https://neovim.io/doc/user/vimfn/#charidx())

Run `--family character-find --cases 84 --seed 51833` for composed
characters, tab and Return targets, CRLF, counted repeats, and several
selections. Seeds 51833 and 73691 matched Helix across all 168 cases.
The previous wrapper differed in 27 of the first 42 cases with seed 51833.
[Differential fuzzer](tests/differential/fuzz.py)

The benchmark times the mapped searches after setting up the buffer and
selections. Each value is the median of three interleaved process medians
with seven trials each.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Nearby find on a long Unicode line | 0.249 ms | 0.210 ms |
| Miss across 300 short rows | 0.099 ms | 0.119 ms |
| Find 3,000 matches forward | 74.652 ms | 0.314 ms |
| Find 3,000 matches backward | 164.463 ms | 0.399 ms |
| Find across 300 selections on one line | 15.682 ms | 6.150 ms |

[Character find benchmark](tests/benchmarks/find_char.lua)

The separate 11-trial Insert benchmark at 500 cursors measured median key
latency of 0.72 ms on stock Neovim 0.13, 38.37 ms before the migration,
4.06 ms in the previous wrapper, and 4.15 ms in the updated wrapper.
[Editor benchmark](tests/benchmark.py)

Display-column lookup binary-searches the first grapheme covering the target
column. Neovim's `strdisplaywidth()` measures prefixes and honors tabs and
wide graphemes. Targets past the last cell land on the logical end of the line.
Range normalization and edit validation share a boundary comparator. Public
range accessors return copies so callers can adjust a boundary independently
of its range.
[Position conversion](lua/axelcool1234/helix/position.lua) ·
[Range ordering](lua/axelcool1234/helix/range.lua)

### Comment edits

`comments.lua` owns the toggle mappings, their undo scope, and the comment
leaders used by `J`. It uses the primary range's Tree-sitter language to
resolve injected filetypes through `vim.filetype.get_option()`. If an injection
has no comment string, lookup walks toward the host language. At the host it
uses the current buffer's options, including local overrides. One command
uses the delimiters chosen at the primary range for all selected ranges.
[Comments](lua/axelcool1234/helix/comments.lua) ·
[Injected language lookup](https://neovim.io/doc/user/treesitter/#LanguageTree:language_for_range()) ·
[Filetype option API](https://neovim.io/doc/user/lua/#vim.filetype.get_option())

Line toggles preserve blank lines and each line's indentation. They read
contiguous spans in one `nvim_buf_get_lines()` call and edit just the
delimiters. In a stock 0.13 probe, `4gcc` on four lines aligned comment
tokens, commented an empty line, and moved an extmark inside the second
line to the end of the replaced region. The wrapper's prefix edits kept
the mark on its original grapheme. Block toggles use `s:` and `e:` groups
from `comments`, including HTML's plain `e:` and C's `ex:`. They prefer a
group usable with `O` when the option also lists continuation-only leaders.
[Neovim comment leaders](https://neovim.io/doc/user/change/#format-comments)

Byte-based transaction edits build the logical range once. When both
endpoints are the same, they reuse the byte conversion and clamp the point
once while keeping independent anchor and head tables. Transactions then
project an insertion's single boundary into Neovim's text API once. Calls
that supply an existing `Range` still copy it before holding it for an edit.
[Transaction adapters](lua/axelcool1234/helix/transaction.lua)

Use `--family comments --cases 48` to replay line toggles, undo, and redo
across several selections on Lua lines with shared indentation. The replay
loads Neovim's filetype plugins so the Lua comment options match the
interactive editor. Use `--family injected-comments --cases 48` for Lua and
Python fences in Markdown, including uncommenting, the round trip, Select
mode, and LF and CRLF files. Seeds `58319` and `83019` matched Helix in 96
injected-comment cases. Helix's block toggle can add spaces around selected
text and keep the resulting delimiters selected. The wrapper's block command
wraps the original selection with its configured tokens.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Mapping regression tests](tests/motion.lua)

In the mapped comment benchmark, 500 lines took 3.33 ms before and 3.07 ms
after. At 2,000 lines the result was 13.84 ms and 10.85 ms. These are the
middle results of five 11-trial medians per build. Run
`nvim --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/comments.lua 2000`
for the larger fixture.
[Comment benchmark](tests/benchmarks/comments.lua)

In the separate 11-trial Insert benchmark at 500 cursors, median key latency
was 0.72 ms on stock 0.13, 39.86 ms on the pre-migration wrapper, 4.23 ms on
the preceding 0.13 wrapper, and 4.27 ms on the updated wrapper.
[Editor benchmark](tests/benchmark.py)

### Paste and blank-line insertion

`p` and `P` share the paste module. Repeated register text and its parsed
lines are reused across selections. Linewise paste groups edits at the same
original line boundary and applies them from bottom to top. Complete rows
use `nvim_buf_set_lines()`. Partial rows use `nvim_buf_set_text()`, including
`p` at an unterminated EOF, where the register text begins immediately after
the last byte. Mixed register values keep their own byte spans after
conversion to the destination's line ending. Normal-mode paste selects each
inserted span and keeps the primary on its own span. Select-mode paste maps
the original selections through the edits.
[Paste](lua/axelcool1234/helix/paste.lua) ·
[Helix paste](https://github.com/helix-editor/helix/blob/dac31c731c0e3043ebe75027dc50654491cafd73/helix-term/src/commands.rs#L5008-L5077) ·
[Neovim line API](https://neovim.io/doc/user/api/#nvim_buf_set_lines())

`[<Space>` and `]<Space>` count requests at each original row boundary and
pass a single newline string per group to Neovim's line API. The command
keeps inserted rows outside the original selection and retains its
direction, primary, and mode. At an unterminated EOF, the transaction
appends at the last byte so extmarks there can follow the insertion. The
final empty API row becomes the logical final newline, represented by
`'endofline'`. This also handles an empty file's single placeholder row.
History records the presence of the newline so undo can restore a zero-byte
file even when Neovim initially reported `'endofline'` as set.
[Blank-line commands](lua/axelcool1234/helix/line_breaks.lua) ·
[Transaction](lua/axelcool1234/helix/transaction.lua) ·
[History](lua/axelcool1234/helix/history.lua) ·
[Helix newline insertion](https://github.com/helix-editor/helix/blob/dac31c731c0e3043ebe75027dc50654491cafd73/helix-term/src/commands.rs#L6918-L6953)

Run `--family line-inserts --cases 48 --seed 19037` for counted pastes and
blank-line insertions, including shared rows, directed selections, LF and CRLF,
and undo and redo. Seeds 19037 and 28107 matched Helix in 96 cases. The test
keeps a row after every target. Use
`--family line-paste-eof --cases 96 --seed 93653` for targets on the last
row, mixed register entries, trailing
blank rows, and LF or CRLF with and without a final newline. Seeds 93653
and 40321 matched Helix in 192 cases. The previous wrapper differed in 20
of the first 48 cases with seed 93653.

In the mapped paste benchmark, 300 distinct rows took 5.344 ms before the
EOF fix and 4.859 ms after it. For 600 selections on 30 rows, the Normal-mode
medians were 10.429 and 10.437 ms. The Select-mode medians were 14.997 and
12.974 ms. Each value is the median of three interleaved seven-trial medians.
[Line insertion benchmark](tests/benchmarks/line_inserts.lua)

The separate 11-trial, 500-cursor Insert benchmark measured 0.70 ms per key
in stock 0.13, 37.82 ms before the migration, 4.02 ms in the previous wrapper,
and 4.12 ms after the paste, indentation, and jumplist changes.
[Editor benchmark](tests/benchmark.py)

Run `--family line-breaks --cases 144 --seed 89417` for blank-line insertion
above and below empty files, unterminated rows, and selections that end on
a newline. It exercises LF and CRLF, shared insertion rows, both selection
directions, and undo or redo. All 288 cases with seeds 89417 and 57883
matched Helix. The preceding wrapper differed in 20 of the first 48 cases
with seed 89417.
[Differential fuzzer](tests/differential/fuzz.py)

The line-insertion fixture measures the mapped `2]<Space>` after selection
setup. Each result is the median of three interleaved seven-trial medians.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Insert blank lines for 600 selections across 30 rows | 15.093 ms | 14.974 ms |
| Insert blank lines for 600 selections on one row | 11.896 ms | 12.117 ms |

[Line insertion benchmark](tests/benchmarks/line_inserts.lua)

The separate 500-cursor Insert benchmark interleaved 11 trials per build.
Median key latency was 0.70 ms in stock 0.13, 37.62 ms in the pre-migration
wrapper, 4.09 ms in the previous wrapper, and 4.10 ms after these changes.
Median Escape latency was 8.13 ms, 56.14 ms, 47.83 ms, and 48.57 ms respectively.
[Editor benchmark](tests/benchmark.py)

### Flash navigation

`flash.lua` owns selection preparation, cancellation, and target application
for `z` and `Z`. Word Flash collects literal matches from the visible rows
with one `matchbufline()` call per window and reads those rows in one
buffer call. Only candidates receiving labels enter the render list.
Printable input uses `strtrans()`, so spaces, backslashes, and other
punctuation can be typed literally even when `keytrans()` displays a
special spelling for the key.
[Flash](lua/axelcool1234/helix/flash.lua) ·
[Neovim buffer matching](https://neovim.io/doc/user/vimfn/#matchbufline())

For a long row with at least eight hits, the picker uses the byte positions
from `vim.str_utf_pos()` when Neovim's grapheme count matches the number
of codepoints. It walks those positions in match order. Rows with compound
graphemes use the ordinary grapheme adapters for match locations and
continuation characters.
[Grapheme adapters](lua/axelcool1234/helix/grapheme.lua) ·
[Neovim UTF-8 offsets](https://neovim.io/doc/user/lua/#vim.str_utf_pos())

The seeded Flash test compares actual picker targets against a
`matchstrpos()` scan across 168 fixtures. The grapheme test checks
the byte scanner at 17,277 offsets. The benchmark times a two-character
query and selection, with seven samples per process and three process
runs per wrapper.
[Flash tests](tests/flash.lua) ·
[Grapheme tests](tests/grapheme.lua) ·
[Flash benchmark](tests/benchmarks/flash.lua)

| Flash workload | Previous 0.13 wrapper | Updated wrapper |
| --- | ---: | ---: |
| Short visible lines | 0.80 ms | 0.83 ms |
| 1,750 visible matches | 12.74 ms | 6.89 ms |
| 2,500 matches on one line | 153.90 ms | 8.15 ms |

At 500 cursors, the separate 11-trial editor benchmark measured median
Insert key latency of 0.71 ms on stock 0.13, 37.42 ms before the multicursor
migration, 4.14 ms on the preceding wrapper, and 3.95 ms with this change.
[Editor benchmark](tests/benchmark.py)

### Tree-sitter textobjects

Captured objects such as `]f`, `[a`, and `maf` use Neovim's
`LanguageTree:tree_for_range()` to find the specific syntax tree at the
cursor. A single language can have several trees in a buffer, such as Lua
in separate Markdown fences. Each command reuses its query results across
selections and counted repeat steps. A later command reads the current
parser state after edits.

The index keeps captures grouped by query match so parameters can include
their punctuation. Movement searches Tree-sitter's native byte endpoints
with `vim.list.bisect()`. Ties choose the longer capture. Commands such as
`maf` use Neovim's row-bounded query iterator on the 64-row block containing
the start of the selection, with an overlap for captures at newlines.
Selections in that block reuse the query result. Containment is checked in
grapheme boundaries. The wrapper prefers the configured Helix textobject
queries and falls back to Neovim's runtime queries.
[Tree-sitter textobjects](lua/axelcool1234/helix/treesitter_textobjects.lua) ·
[Neovim tree lookup](https://neovim.io/doc/user/treesitter/#LanguageTree:tree_for_range()) ·
[Neovim query ranges](https://neovim.io/doc/user/treesitter/#Query:iter_matches())

`syntax_navigation.lua` connects these motions to repeat and jumplist
handling. First and last named sibling and child motions use Tree-sitter's
named child index. The seeded test compares 7,680 containment results to a
whole-tree query, including grouped comments, nested captures, and
selections near EOF. It also runs 120 mapped sibling, child, and repeat
checks.
[Syntax navigation](lua/axelcool1234/helix/syntax_navigation.lua) ·
[Tree-sitter tests](tests/treesitter_textobjects.lua) ·
[Neovim named children](https://neovim.io/doc/user/treesitter/#TSNode:named_child())

Run `--family syntax-textobjects --cases 96 --seed 63097` to compare
counted jumps, forward and reverse repeat, Select mode, function captures
across multiple selections, multiline parameters, and table entries.
The fixtures alternate between Lua files and Markdown with injected Lua
fences. The original function-only fixture matched Helix across 192 cases
with seeds `52849` and `32517`. The expanded fixture matched across 160
cases with seeds `63097` and `50211`.
[Differential fuzzer](tests/differential/fuzz.py)

In a separate Lua replay, `mac` on the first of two comments separated by a
blank line selected the grouped span in both Neovim wrappers. The pinned
Helix replay stayed on the starting cell.

The [Tree-sitter benchmark](tests/benchmarks/treesitter_textobjects.lua)
times the mapped actions with 480 functions and verifies their destinations.

| Workload | Previous 0.13 wrapper | Updated wrapper |
| --- | ---: | ---: |
| `]f`, one selection | 3.12 ms | 2.70 ms |
| `]f`, 120 selections | 291.13 ms | 7.22 ms |
| `maf`, 120 selections | 630.26 ms | 7.39 ms |
| Ten repeat steps | 24.68 ms | 2.25 ms |

The indexed-query follow-up used the same benchmark with arguments
`3000 700`. The reported times are medians from three process runs per
wrapper.

| Workload, 3,000 functions | Preceding 0.13 wrapper | Updated wrapper |
| --- | ---: | ---: |
| `maf`, one selection | 19.98 ms | 1.71 ms |
| `maf`, 700 selections | 185.02 ms | 85.07 ms |
| `]f`, 700 selections | 35.79 ms | 32.68 ms |
| `]Z`, jump to last sibling | 4.86 ms | 0.32 ms |

At 500 cursors, the separate 11-trial editor benchmark measured median
Insert key latency of 0.69 ms on stock 0.13, 37.39 ms before the multicursor
migration, 4.20 ms on the preceding wrapper, and 4.02 ms on this build.
[Editor benchmark](tests/benchmark.py)

### Paragraph motions and textobjects

`[p`, `]p`, `mip`, and `map` share a paragraph scan across the selections
in each command. The scanner reads physical rows in blocks with
`nvim_buf_get_lines()` and caches the edges of blank and nonblank runs.
A short motion in a long file reads only the blocks it reaches. Counted
motion repeats reuse the scan across steps and keep the original motion's
count. Each step still saves its jump. The next command starts a fresh scan
so edits and undo cannot leave cached paragraph boundaries behind.
[Paragraphs](lua/axelcool1234/helix/paragraph.lua) ·
[Neovim buffer line API](https://neovim.io/doc/user/api/#nvim_buf_get_lines())

The wrapper treats Lua ASCII whitespace-only rows as separators. Neovim's
`nextnonblank()` and `prevnonblank()` skip spaces and tabs. Helix tests for
empty lines. The motion builds a directed range at each paragraph boundary
and preserves the anchor cell in Select mode. At EOF, `]p` includes the final
separator and rests on its last selected cell. For an unterminated final
paragraph the cursor rests on its last grapheme.
[Neovim whitespace predicate](https://github.com/neovim/neovim/blob/16d7f0183c8213197910de9c444f7e918d30cf30/src/nvim/ascii_defs.h#L80-L89)

Run `--family paragraphs --cases 144 --seed 719` for Unicode text in LF and
CRLF files, counted motions and textobjects, forward and reverse repeat,
Select mode, and regex-created multicursor selections. The fixtures include
runs that cross a read block and files with or without a final newline.
Seeds 719 and 871641 matched all 288 cases.
[Differential fuzzer](tests/differential/fuzz.py)

The focused benchmark measured `]p` from 300 heads in a 2,400-line
paragraph at 9.91 ms before this pass and 6.17 ms afterward. Ten repeat
steps over 3,200 text rows took 4.90 ms and 3.81 ms. The previous wrapper
uses ten separate repeats to reach the same destination.
[Paragraph benchmark](tests/benchmarks/paragraph.lua)

### Indentation textobjects

`mii` and `mai` use Neovim's `indent()` to measure leading spaces and
tabs. With `vartabstop` set, the textobject measures the prefix using
`tabstop` so that it follows Helix's fixed tab width. Each command caches
level lookups and the most recently scanned run for each threshold and
direction. Overlapping selections can reuse these runs. The next command
reads the current buffer and options.
[Indentation module](lua/axelcool1234/helix/indentation.lua) ·
[Neovim indent API](https://neovim.io/doc/user/vimfn/#indent())

A trailing blank row ends the range at that row's first boundary. This
includes the preceding line ending and excludes the blank row's own
line ending. The range preserves its direction, including when extended in
Select mode. The match module owns the prompt and repeat
registration. Indentation repeats retain the count of the original command.
[Match commands](lua/axelcool1234/helix/match.lua)

Run `--family indentation --cases 72 --seed 37411` to replay the mappings
against Helix. Seeds 37411 and 70823 matched across all 144 cases. The
previous wrapper differed in 18 of the first 36 cases with seed 37411.
The fixtures include tabs, mixed prefixes, blank rows, LF and CRLF,
overlapping selections, and counted repeats. The Lua model test compares
9,216 spans to a linear scan with a fixed seed.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Indentation model test](tests/indentation.lua)

The benchmark times the mapped `mii` command after cursor setup. The
120-cursor fixture starts all ranges inside one block and checks that
they merge into the full block. The values are the medians of three
interleaved process runs, each with seven trials.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| One cursor in a four-row block | 0.469 ms | 0.321 ms |
| One cursor in a 1,200-row block | 4.209 ms | 0.614 ms |
| 120 cursors in a 1,200-row block | 843.096 ms | 1.249 ms |

[Indentation benchmark](tests/benchmarks/indentation.lua)

The separate editor benchmark interleaved 11 Insert-mode trials at 500
cursors.

| Build | Median per key | p95 per key | Median Escape |
| --- | ---: | ---: | ---: |
| Stock Neovim 0.13 | 0.69 ms | 0.89 ms | 8.09 ms |
| Pre-migration wrapper | 38.14 ms | 45.33 ms | 57.85 ms |
| Previous wrapper | 4.13 ms | 6.73 ms | 48.70 ms |
| Updated wrapper | 4.16 ms | 6.68 ms | 49.10 ms |

[Editor benchmark](tests/benchmark.py)

### Vertical selection commands

`C` and `Alt-C` compute the requested copies from each original selection,
then normalize and publish the result once. Both endpoints use the same
display columns as the source. A destination can be skipped because its line
is too short or because the column falls inside a tab or wide glyph. The
scan shares display-column lookups across rows with identical text for the
duration of the command.
The last copy of the primary becomes primary. If that selection reaches a
buffer edge, the other selections can still copy independently. Copying
resets the desired column used by the next vertical movement, including
when no destination matches.
[Vertical selections](lua/axelcool1234/helix/vertical_selection.lua)

Textual vertical moves, page scrolling, and cloning share range planning
in `vertical_selection.lua`. Movement keeps each range's desired column
when a short row forces it to land earlier. Cloning requires the start of
a cell at each endpoint.

For rows of at least 128 bytes in the current buffer, the position adapter
can use `virtcol2col()` to locate a candidate byte offset. It checks the
candidate against the same `strdisplaywidth()` prefixes used by the text
lookup, including the tie with an earlier zero-width cell. Inline virtual
text can move the screen column, and the native lookup clamps past EOL.
When the candidate fails the check, the adapter uses the text search.
Wrapped rows with linebreak, breakindent, or showbreak also use the text
search. The logical empty row after a terminal newline follows the same
text rules.
[Position adapter](lua/axelcool1234/helix/position.lua) ·
[Neovim width and column APIs](https://neovim.io/doc/user/vimfn/#virtcol2col())

`Alt-s` splits the existing half-open ranges at line boundaries. It preserves
the newline cell for a piece that contains only a newline, selects the first
piece as primary, and reads each range's endpoints once.

Run `--family clone --cases 88 --seed 13897` for upward and downward copies,
short lines, tabs, wide glyphs, reversed and multiline ranges, movement
after copying, and delete with undo and redo. Seeds 13897 and 59887 matched
Helix in all 176 cases.
Run `--family split-lines --cases 48 --seed 5121` for whole-buffer, partial,
reversed, newline-only, and regex-created selections in LF and CRLF files.
Seeds 5121 and 17713 matched in all 96 cases.
[Differential fuzzer](tests/differential/fuzz.py)

Run `--family display-columns --cases 64 --seed 97871` for long rows,
exact-column tab and wide-glyph skips, preferred columns across short rows,
and backward or multiline selections. The fuzzer disables wrapping and
holds emoji prefixes constant across rows because the pinned editors
assign different widths to some emoji sequences. Seeds 97871 and 28221
matched Helix in all 128 cases. The Lua model separately
compares the native lookup against the text lookup across variable tabs,
list and wrap options, malformed UTF-8, NUL, and inline extmarks.
[Selection model tests](tests/selection_model.lua)

The following medians are the middle results of three seven-trial runs.
The lookup fixture measures one conversion from a display column to a
grapheme column. The mapped workloads also publish and render the ranges.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Display lookup on a long Unicode row | 0.80 ms | 0.26 ms |
| Clone across 120 distinct long Unicode rows | 98.42 ms | 61.23 ms |
| Clone across 120 identical long Unicode rows | 47.60 ms | 2.71 ms |
| `gj` across 500 selections on long rows | 186.25 ms | 10.45 ms |

The separate 11-trial Insert benchmark at 500 cursors measured median key
latency of 0.71 ms on stock 0.13, 37.69 ms before the multicursor migration,
3.97 ms in the preceding wrapper, and 4.11 ms in the updated wrapper.
[Motion benchmark](tests/benchmarks/motion.lua) ·
[Vertical-selection benchmark](tests/benchmarks/vertical_selection.lua) ·
[Editor benchmark](tests/benchmark.py)

### Line bounds and indentation

`gg`, `gh`, `<Home>`, `G`, and `ge` share the first-column motion in
`motion.lua`. A plain cursor uses `nvim_win_set_cursor()` directly. Active
previews go through the selection model so anchors and the primary selection
survive. The linewise fuzzer includes counted file starts and line starts
with single and multiple selections, including select mode. The focused
benchmark measured 1,000 direct line-start calls at 10.29 ms before and
1.00 ms afterward.
[Motions](lua/axelcool1234/helix/motion.lua) ·
[Motion benchmark](tests/benchmarks/motion.lua)

`x`, `X`, and `Alt-x` use half-open line bounds from the range model.
`X` groups selections that expand onto overlapping rows and constructs
one range per group. `Alt-x` keeps fully selected rows, including an
unterminated last line. When a multiline selection contains no complete
row, it moves to the first cell on the second row. A newline belongs to
the row that ends with it.
[Vertical selections](lua/axelcool1234/helix/vertical_selection.lua) ·
[Range model](lua/axelcool1234/helix/range.lua)

`>` and `<` group selected physical rows and pass each group to Neovim's
ranged shift command. Right shift skips rows containing only Unicode
whitespace. Repeating the operator in the Ex command applies a
count in one pass. The Lua command string carries that repeated operator
because `nvim_cmd()` does not accept it as a separate argument. The layout
module uses `keepjumps`, tracks the original selections with extmarks, and
records the edit in one undo scope. It also compensates for Ex reversing shift
directions in a right-to-left window.
[Layout](lua/axelcool1234/helix/layout.lua) ·
[Neovim shift commands](https://neovim.io/doc/user/change/#:>)

Right shifts with `preserveindent` enabled and `expandtab` disabled still
apply one level at a time. Each step can preserve spaces written by the
previous step. Comparing the resulting text and extmark positions against
repeated Normal-mode shifts matched all 768 option and count combinations
after accounting for that case and right-to-left windows. Grouped line bounds
matched individual expansion in 8,000 randomized selection comparisons.

Run `--family linewise --cases 68 --seed 70427` to compare line starts,
normalization, counted shifts, overlapping row selections, and undo and redo
with Helix. Seeds 70427 and 39113 matched in all 136 cases. The fixtures use
a shared `.editorconfig` with four-space indentation. Run
`--family indent-blank --cases 48 --seed 81205` to exercise ASCII and
Unicode blank rows among split, forward, and backward selections. Both
seeds 81205 and 67100 matched Helix in all 96 cases.
[Differential fuzzer](tests/differential/fuzz.py)

### Trimming selections

`_` uses Neovim's bundled LPeg matcher to scan Unicode `White_Space` at
each edge. The property matches Rust's `char::is_whitespace` in Helix and
includes nonbreaking spaces. The scan snaps to the full boundary grapheme,
so a space with a combining mark survives as a unit. It reads the edge row
first, then requests batches of up to 64 rows when the selection extends over
more whitespace. Both scans stay within the selected text.
[Neovim LPeg](https://neovim.io/doc/user/lua/#vim.lpeg) ·
[Rust whitespace property](https://doc.rust-lang.org/std/primitive.char.html#method.is_whitespace) ·
[Trim scanner](lua/axelcool1234/helix/trim.lua)

Trim preserves direction on every surviving range, including one-grapheme
ranges. If the primary is dropped, the last survivor becomes primary. If
every range is dropped, the primary collapses to its cursor and the current
mode stays active.
[Range trimming](lua/axelcool1234/helix/range.lua) ·
[Selection trimming](lua/axelcool1234/helix/selection.lua) ·
[Trim command](lua/axelcool1234/helix/selection_commands.lua)

Run the differential fuzzer with `--family trim --cases 48 --seed 71239`
for ASCII whitespace and `--family unicode-trim --cases 64 --seed 24053`
for Unicode whitespace, combining characters, embedded NULs, clipped
ranges, long blank spans, and disappearing primary selections.
All 48 ASCII cases and all 128 Unicode cases matched Helix with seeds
71239, 24053, and 90371. The previous wrapper differed on all 32 Unicode
cases in the baseline run with seed 24053.
[Differential fuzzer](tests/differential/fuzz.py)

The trim fixture exercises the actual `_` mapping on both wrappers. Each
value is the median of five interleaved process medians, with seven trials
per process.

| Workload | Previous wrapper | LPeg trim |
| --- | ---: | ---: |
| Trim 3,600 spaces around a short line | 0.218 ms | 0.171 ms |
| Trim 100,000 spaces on one line | 1.190 ms | 0.341 ms |
| Trim 4,000 whitespace-only rows | 0.956 ms | 0.673 ms |

[Trim benchmark](tests/benchmarks/trim.lua)

The 500-cursor Insert benchmark interleaved 11 trials across four builds.

| Build | Median per key | p95 per key | Median Escape |
| --- | ---: | ---: | ---: |
| Stock Neovim 0.13 | 0.70 ms | 0.89 ms | 8.40 ms |
| Pre-migration wrapper | 38.27 ms | 45.86 ms | 57.16 ms |
| Previous wrapper | 4.07 ms | 6.93 ms | 49.36 ms |
| LPeg trim | 4.07 ms | 7.19 ms | 50.04 ms |

[Editor benchmark](tests/benchmark.py)

### Alignment, joins, and rotation

`&` measures the display column of each directed selection's head using
`strdisplaywidth()`. A forward selection includes the width of its last
grapheme, including a tab or a wide character. The measurement uses the
buffer text, so wrapping and virtual text do not affect it. The widest gap
at each ordinal column determines the padding to insert at each selection's
lower boundary. The transaction keeps padding outside touching ranges and
moves empty insertion points past their own padding.
[Alignment](lua/axelcool1234/helix/alignment.lua) ·
[Helix alignment](https://github.com/helix-editor/helix/blob/dac31c731c0e3043ebe75027dc50654491cafd73/helix-term/src/commands.rs#L1085-L1156) ·
[Neovim display width](https://neovim.io/doc/user/vimfn/#strdisplaywidth())

Alignment rejects selections that span a line break and leaves Select mode
active on rejection. With every selection on one row, there is no other
row to align against, so it exits Select mode without calculating widths or
opening an edit.

Run `--family alignment --cases 96 --seed 74839` for tabs, wide and composed
graphemes, touching selections, reversed ranges, and uneven selection
counts across rows. Cases vary line endings and compare the result of `&`,
undo, or redo. All 192 cases with seeds 74839 and 22691 matched Helix. The
preceding wrapper differed in 20 of the first 48 cases with seed 74839.
[Differential fuzzer](tests/differential/fuzz.py)

The layout fixture times `&` after preparing the selections. Each value
is the median of three interleaved process medians with seven trials each.
The single-row fixture has tabs and wide graphemes before its selections and
checks that `&` exits Select mode with every selection intact. The uneven
fixture's process medians ranged from 42.073 to 49.971 ms before the change
and from 35.983 to 49.976 ms after it.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Align 100 rows with five selections each | 13.598 ms | 13.985 ms |
| Align 350 rows with 750 selections on the last row | 46.952 ms | 40.069 ms |
| Align 1,000 selections on one row | 35.346 ms | 0.592 ms |

[Layout benchmark](tests/benchmarks/layout.lua)

The separate 500-cursor Insert benchmark interleaved 11 trials per build.
Median latency was 0.70 ms per key in stock 0.13, 37.71 ms in the
pre-migration wrapper, 4.07 ms in the previous wrapper, and 4.09 ms after
the alignment change. Median Escape latency was 8.74 ms, 55.29 ms, 48.78 ms,
and 48.47 ms respectively.
[Editor benchmark](tests/benchmark.py)

`J` and `Alt-J` use the same row edits to remove indentation and matching
comment leaders from Neovim's buffer-local comment options. The join planner
reads contiguous spans of the original buffer together and coalesces edits
when they consume every character on an intervening line. The transaction
applies each resulting span with `nvim_buf_set_text()`, so native extmarks on
retained text follow the joined lines. `J` maps existing selections through
the edits using extmark gravity at the trimmed boundaries. A selection that
collapses selects the next grapheme when there is one. `Alt-J` selects the
inserted spaces with the first as primary and keeps the mapped selection
when the join inserts none.
[Join planner](lua/axelcool1234/helix/join.lua) ·
[Helix join implementation](https://github.com/helix-editor/helix/blob/dac31c731c0e3043ebe75027dc50654491cafd73/helix-term/src/commands.rs#L5388-L5478)

A selection confined to the final physical row can join to the virtual row
after the final newline. The transaction represents that change through
`'endofline'`, and undo and redo restore the option with the selection
snapshot. Both join commands keep Select mode active. Native `J` applies
Neovim's spacing rules for trailing whitespace and closing parentheses, so
the wrapper uses the buffer APIs to apply Helix's separator rules.
[Transaction](lua/axelcool1234/helix/transaction.lua) ·
[History](lua/axelcool1234/helix/history.lua) ·
[Neovim join command](https://neovim.io/doc/user/change/#J)

Rotation uses modular indices over the normalized selection order. Primary
rotation changes the index in the preview snapshot and skips publishing when
the count lands on the current primary. Content rotation retains each
destination's preferred display column and uses the same transaction planner
as replacement commands. This lets touching ranges use Helix's mapping for
adjacent replacements, including across LF, CRLF, and the final newline.
The native text APIs apply the edits and move the tracking marks.
[Rotation](lua/axelcool1234/helix/rotate.lua) ·
[Adjacent replacement mapping](lua/axelcool1234/helix/replacement_selection.lua) ·
[Neovim buffer text API](https://neovim.io/doc/user/api/#nvim_buf_set_text())

Undo restores the original primary in the wrapper. Helix records the rotated
primary before applying the text edit, so its undo keeps that primary.
Undo, redo, earlier, and later preserve the active mode while restoring the
snapshot. The rotation regression checks the ranges, primary, and Select
mode across those commands.
[History](lua/axelcool1234/helix/history.lua) ·
[Motion tests](tests/motion.lua)

Run `--family layout --cases 48 --seed 53119` for alignment, join, and
separator selection cases with uneven rows, Unicode, and multiple line
endings. Seeds 53119 and 76207 cover 96 cases. Run
`--family joins --cases 192 --seed 52131` to exercise both join commands,
directed selections, multiple selections requesting the same break, and
blank rows or mixed Rust comment leaders. It also exercises selections that
consist entirely of indentation or line breaks. The cases vary LF, CRLF, and
the presence of a final newline and compare state after joining, undo, or redo.
All 384 cases with seeds 52131 and 83933 matched Helix. The wrapper from
before the join changes differed in 34 of the first 48 cases with seed 52131.

The layout fixture times the mapped `J` after preparing the selection. Each
value is the median of three interleaved process medians with seven trials
each. The blank-row fixture turns 499 individual line breaks into a single
buffer edit.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Join 500 nonblank rows | 3.869 ms | 3.706 ms |
| Join across 498 blank rows | 2.625 ms | 0.385 ms |

[Layout benchmark](tests/benchmarks/layout.lua)

The editor benchmark interleaved 11 trials per build. The 500-cursor
workload exercises Insert mode separately from joins. The previous and
updated 0.13 wrappers measured 89.08 ms and 89.00 ms for warm empty startup.

| Build | Median per key | p95 per key | Median Escape |
| --- | ---: | ---: | ---: |
| Stock Neovim 0.13 | 0.71 ms | 0.90 ms | 8.92 ms |
| Pre-migration wrapper | 38.21 ms | 45.38 ms | 57.82 ms |
| Previous wrapper | 4.11 ms | 6.80 ms | 48.60 ms |
| Updated wrapper | 4.20 ms | 7.00 ms | 49.37 ms |

[Editor benchmark](tests/benchmark.py)

Use `--family rotations --cases 40 --seed 18301` for counts in both directions,
including counts larger than the number of selections. Rotation replays
check each editor's undo primary and compare buffer bytes and selection ranges
after editing, undo, redo, and a second undo. Seeds 18301 and 44017 matched
across 80 cases and 400 checkpoints.

Run `--family adjacent-rotations --cases 96 --seed 38471` to compare
rotation and redo with touching selections, variable-length replacements,
Unicode, and backwards selections. Seeds 38471 and 67037 matched across
all 160 cases. The previous wrapper differed in all 32 baseline cases
with seed 38471. Applying the replacement planner alone left eight
Select-mode redo differences in the 96-case run. Preserving the active
mode during history restoration resolved those differences.
[Differential fuzzer](tests/differential/fuzz.py)

Run `--family primary-rotations --cases 72 --seed 39871` for repeated
primary advances, counts, backward ranges, Select mode, and rotation
before replacement, Insert, and undo. Seeds 39871 and 76849 matched Helix
across all 144 cases.
[Primary rotation fuzzer](tests/differential/fuzz.py)

The rotation benchmark times the mappings after selecting 500 disjoint spans
on one line. Each value is the median of three interleaved process medians
with seven trials each.

| Workload | Previous wrapper | Updated wrapper |
| --- | ---: | ---: |
| Advance the primary | 7.982 ms | 6.943 ms |
| Wrap to the current primary | 7.238 ms | 0.277 ms |
| Rotate the contents | 15.819 ms | 16.210 ms |

[Rotation benchmark](tests/benchmarks/rotations.lua)

The separate 11-trial Insert benchmark at 500 cursors measured median
key latency of 0.71 ms on stock Neovim 0.13, 38.23 ms before the migration,
4.11 ms in the previous wrapper, and 4.14 ms in the updated wrapper.
[Editor benchmark](tests/benchmark.py)

The extmark reuse follow-up repeated the same rotation fixture. These
values are medians of seven interleaved process medians, with seven
trials per process.

| Workload | Previous wrapper | Extmark reuse |
| --- | ---: | ---: |
| Advance the primary | 7.467 ms | 0.759 ms |
| Wrap to the current primary | 0.325 ms | 0.023 ms |
| Rotate the contents | 17.614 ms | 18.269 ms |

[Rotation benchmark](tests/benchmarks/rotations.lua)

The separate 11-trial Insert benchmark at 500 cursors measured median
key latency of 0.70 ms on stock Neovim 0.13, 39.14 ms before the migration,
4.17 ms in the previous wrapper, and 4.28 ms in the extmark reuse build.
The p95 per-key measurements were 0.87 ms, 46.11 ms, 6.82 ms, and 7.65 ms.
[Editor benchmark](tests/benchmark.py)

### Macro recording and replay

`macro.lua` owns the `Q` and `q` mappings. Recording uses a native register.
The Helix stop restores that register's contents and type as of the stop,
including changes made during recording. Only the mapped stop contributes a
trailing `Q` to strip. `RecordingLeave` clears the statusline indicator when
either Helix or a native command stops recording. Uppercase and lowercase
Helix register names remain distinct.

Counted playback of recorded keys uses Neovim's `[count]@z` with the
outer input queue saved. This lets native multicursor Insert replay and
nested macros finish before surrounding keys resume. Arbitrary registers
still use a bounded `:normal!` invocation per repetition, since unfinished
commands could otherwise consume keys from the next repetition. Register
restoration uses `getreginfo()` and `setreg()` and preserves any change to
the unnamed register's target made during playback.

Run `--family macros --cases 72 --start all --seed 42` to compare macro
playback with the same commands entered directly. The fixtures cover the
literal `Q` operand, nested registers, prompt cancellation, and insertion
with multiple selections. In the focused benchmark, 1,000 repetitions of a
callback mapping took 6.50 ms before and 4.62 ms afterward. Repeating Helix
`l` 300 times took 5.05 ms and 4.36 ms.
[Macro implementation](lua/axelcool1234/helix/macro.lua) ·
[Macro benchmark](tests/benchmarks/macros.lua) ·
[Neovim macro commands](https://neovim.io/doc/user/repeat/#complex-repeat)

### Search prompts and repeat

The search module owns `/`, `?`, `n`, `N`, and the search-from-selection
commands. It saves the native search register with `getreginfo()` and restores
it on cancellation along with the selection, mode, and window view. The
prompt advances from `CmdlineChanged` and queues confirmation ahead of the
remaining keys when leaving the command line. Keep that ordering for macros.
At `CmdlineLeave`, the callback reads `v:char` to recognize Escape during
macro replay and sets `v:event.abort` through Vimscript to prevent the raw
prompt from also executing. Lua's `vim.v.event` returns a copy of the event.
The selection commands share regex compilation through `regex.lua`.
[Search](lua/axelcool1234/helix/search.lua) ·
[Neovim command-line events](https://neovim.io/doc/user/autocmd/#CmdlineLeave)

`searchpos()` supplies the next start in the requested direction. The
wrapper then pins the pattern to that byte column with `%Nc` and appends
`\zs` to ask Neovim for the exclusive end. Keep the pin and the noncapturing
group when changing this lookup. They preserve the selected occurrence and
the priority of alternatives. An exclusive end at column one includes the
preceding newline. Patterns with their own `\zs` or `\ze`, cursor-relative
assertions, or a terminal backslash use the previous single-line
`matchbufline()` lookup. A native search API that returns both byte endpoints
could replace the pinned lookup and cover those patterns directly.

A counted repeat advances from the edge of each match, restores the window
view once, and publishes the final selection. Run
`--family search --cases 64 --seed 9281` to replay
forward and backward prompts, cancellation, counted repeats, and explicit
registers. Seeds 9281 and 61013 matched in 128 cases, half with multiline
patterns, covering Unicode, LF, CRLF, and files without a final newline.
[Neovim search API](https://neovim.io/doc/user/vimfn/#searchpos())

Run [the search benchmark](tests/benchmarks/search.lua) with either wrapper
using `nvim --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/search.lua`.
Each sample times the mapped `n` command and verifies the final match.

| Search repeat | Previous 0.13 wrapper | Updated 0.13 wrapper |
| --- | ---: | ---: |
| 100 matches on a line with 6,000 matches | 367.40 ms | 2.02 ms |
| 100 matches on separate lines | 1.46 ms | 1.25 ms |
| One match on a short line | 0.08 ms | 0.09 ms |

In the separate editor benchmark, the median key at 500 cursors took
0.72 ms in stock 0.13, 37.35 ms in the pre-migration wrapper, 3.80 ms in
the preceding 0.13 wrapper, and 3.92 ms in this build.

### Motion repeat and diagnostic jumps

`repeat_motion.lua` owns the forward and reverse commands remembered by
`Alt-.` and `Alt->`. Find and till retain the original count and character.
Reversing a repeat leaves the remembered direction available for the next
forward repeat. Registration is synchronous so an immediately queued repeat
sees the preceding motion. The native `CmdAtom` test also checks replay of
the resolved find keys. Run `--family motion-repeat --cases 72 --seed 52103`
to compare counted, reversed, extended, and multicursor find and till repeats
with Helix.
[Repeat implementation](lua/axelcool1234/helix/repeat_motion.lua) ·
[Neovim semantic repeat](https://neovim.io/doc/user/repeat/#cmdatom)

Counted diagnostic jumps read `vim.diagnostic.get()` once per command.
The index groups diagnostics by line and converts each starting byte column
to a grapheme column once. `vim.list.bisect()` then finds the next stop for
each selection. A count step advances from the cursor of the selected range,
so it can skip diagnostics starting inside that range. Duplicate starts
within one grapheme share a navigation stop. A counted `Alt-.` or `Alt->`
advances one diagnostic per repetition using one index. It publishes each
intermediate selection for the jumplist and opens the float at the final
destination. The next command reads fresh diagnostics.
The Lua diagnostics suite compares 512 seeded queries with an independent
linear scan across Unicode and multiline spans.
[Diagnostics](lua/axelcool1234/helix/diagnostics.lua) ·
[Diagnostics tests](tests/diagnostics.lua) ·
[Neovim bisect API](https://neovim.io/doc/user/lua/#vim.list.bisect())

### Offset lookup in regex selections

`regex_match.lua` prepares the bounded patterns and converts matches to
selection ranges. It uses complete edge lines to preserve anchor and
word-boundary context. The joined matcher caches offsets, including a synthetic
final row when needed. The consuming path calls `matchstrlist()` once per selection,
so Neovim compiles the bounded pattern once and returns the matches in order.
`matchstrlist()` stops at the first zero-width match. The Lua iterator resumes
at that boundary, applies Helix's empty-match rules, and advances by grapheme.
Keep both start and end assertions when changing the bulk matcher, including
when a pattern uses `\zs` or `\ze` to move the reported endpoints.
[Neovim string match API](https://neovim.io/doc/user/vimfn/#matchstrlist())

Selections confined to one physical row can use `vim.regex():match_line()`
when the row contains NUL. Column assertions preserve context before the
start and bound greedy matches at the end. For patterns without backslashes,
percent atoms, or literal newlines, `matchbufline()` can batch matches within
each row, including when the selection spans several rows. The matcher treats
the boundary after the final newline as an empty row for zero-width matches.
`matchbufline()` can also match the internal representation of NUL with `\n`.
For selections spanning multiple rows, patterns with escapes or percent
atoms still use the joined string matcher and inherit its NUL limitation.
[Matching module](lua/axelcool1234/helix/regex_match.lua) ·
[Neovim native line matching](https://neovim.io/doc/user/lua/#regex:match_line()) ·
[Neovim buffer batch matching](https://neovim.io/doc/user/vimfn/#matchbufline())

Run `--family nul-regex --cases 72 --seed 90583` for `s`, `S`, `K`, and
`Alt-K` on clipped and whole-buffer ranges with NUL, Unicode, LF, and CRLF.
Seeds 90583 and 19031 matched Helix across all 144 cases. The Lua suite also
checks literal NUL, zero-width matches, anchors, greedy endpoints, backward
splits, and the logical EOF row.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Regex tests](tests/regex.lua)

A 1,000-span comparison matched the physical coordinates
from `vim.pos.offset()`. Median endpoint conversion was 0.61 ms with the
cached offsets and 5.12 ms through the position API. Revisit that tradeoff if
Neovim offers batched lookup or a direct offset-to-position conversion for
many matches. [Regex selection](lua/axelcool1234/helix/regex.lua) ·
[Neovim position API](https://neovim.io/doc/user/lua/#vim.pos.offset())

For 3,000 matches in one range, the matcher alone went from 16.68 ms to
11.85 ms. With 1,500 matches across 500 ranges it went from 7.99 ms to
7.02 ms. The zero-width fixture measured 2.83 ms and 2.87 ms. The full
selection command, including the selection model and preview, took
111.89 ms before batching and 100.27 ms after batching for 3,000 selections.

An 11-trial run of `--regex-matches 500 3000` measured these medians after
moving the matcher into `regex_match.lua`. Stock runs the raw matcher.
Configured builds also construct, normalize, and preview the selections.

| Build | 500 matches | 3,000 matches |
| --- | ---: | ---: |
| Stock 0.13 | 0.86 ms | 3.67 ms |
| Pre-migration 0.12.6 | 40.81 ms | 163.11 ms |
| Previous 0.13 wrapper | 25.27 ms | 91.79 ms |
| Updated 0.13 wrapper | 24.07 ms | 88.82 ms |

The same builds measured 0.70 ms, 37.71 ms, 3.98 ms, and 4.20 ms per
Insert keystroke at 500 cursors, respectively.
[Editor benchmark](tests/benchmark.py)

On a single line containing `("a\0b "):rep(600)` with `noendofline`, calling
`regex.select()` on the whole buffer with `a.b` took 13.70 ms with repeated
`match_line()` calls and 9.82 ms with `matchbufline()` batching. The updated
matcher took 2.22 ms for the same 600 matches spread evenly across 30 rows.
These are the middle results of three seven-trial medians after two warmups
per run. The benchmark checked 600 ranges and the primary selection text
after each call.
[Regex matcher](lua/axelcool1234/helix/regex_match.lua)

### Regex selection commands

`regex.lua` owns `s`, `S`, `K`, and `Alt-K`, including their prompts,
register selection, and jumplist snapshots. Each command prepares the
multiline pattern once and adds a bound for each selection. `K` and
`Alt-K` stop after the first match. The ordinary path uses `match()` with a
starting byte and a match count of one to preserve the surrounding text for
anchors and word boundaries. The buffer path uses `match_line()`.
An empty match at the exclusive end counts for filtering. `s` excludes
that match from its results. `S` preserves source direction and keeps the
first piece of the old primary as primary. Helix makes the first result
primary and emits forward splits.
[Regex selection](lua/axelcool1234/helix/regex.lua) ·
[Neovim first-match API](https://neovim.io/doc/user/vimfn/#match())

### Merging selections

The selection model merges ranges in document order using their half-open
boundaries. The consecutive merge builds one output span per group and
preserves the group containing the old primary. During a merge, an insertion
point supplies its block cursor cell. This keeps the behavior of merges
following zero-width regex matches.
[Selection model](lua/axelcool1234/helix/selection.lua)

Run `--family regex-selections --cases 72 --seed 11957` for anchored,
clipped, and multiline filtering, regex splits, and merges with multiple
primary positions and reversed ranges. Seeds 11957 and 98231 matched Helix
in all 144 cases. Independent comparisons against the previous wrapper
matched 69,471 filter decisions and 10,400 merge results.
[Differential fuzzer](tests/differential/fuzz.py)

## Local patches

When updating a plugin, build once with the patch applied and once with the
candidate upstream behavior in an isolated change. Keep the editor binary,
fixture, and other patches fixed between the two builds. Run the correctness
checks below as well as the benchmark. A rebased patch can still apply while
the upstream cache, replay, or event ordering has changed.

### cmp-buffer multicursor indexing

[cmp-buffer-multicursor.patch](patches/cmp-buffer-multicursor.patch) was written
against the Nixpkgs `0-unstable-2025-04-01` package. Upstream indexes every
`on_lines` notification immediately. During 0.13 multicursor replay these
notifications include every intermediate edit of the same line. In the
500-cursor benchmark, the old watcher indexed 9,481 lines at Escape and the
batched watcher indexed 499. Neovim still emitted 9,481 notifications.
[cmp-buffer upstream](https://github.com/hrsh7th/cmp-buffer)

The patch uses `v:cascading` to mark dirty rows in the existing line table and
schedules a flush. It preserves synchronous line-count and row-shift
bookkeeping, so pending dirty rows move with ordinary rows when a cascade
inserts or deletes lines. The flush reads final buffer text and visits only
dirty rows. Completion lookup and locality sorting can flush early when they
need fresh results. Reload clears the pending range, and a scheduled callback
on a closed buffer returns without touching it.

On a plugin update, check the meaning of false entries in `lines_words`,
the cache invalidation flags, and both completion readers. Exercise insert,
backspace, multiline insertion, and undo. Compare final candidates and
locality against a fresh index. The embedded regression test expects the two
secondary lines in its Escape fixture to be indexed once each. Update that
assertion if upstream uses a different batching scheme while retaining the
behavior it measures. Drop the patch when upstream yields current completion
results through replay and achieves comparable indexing work and latency.
[Regression fixture](tests/native_multicursor.lua)

### todo-comments multicursor invalidation

[todo-comments.nvim-multicursor.patch](patches/todo-comments.nvim-multicursor.patch)
targets the version 1.5.0 highlighter. Upstream invalidates the changed range
and its multiline context on each notification, even with a refresh already
queued. During a cascade the local patch clears the validity table once and
lets the existing timer highlight the visible windows. Its dirty flag resets
when the timer begins that update. The same invalidation path handles both
buffer and Tree-sitter callbacks, and the smaller incremental path still
handles ordinary edits outside a pending batch.
[todo-comments upstream](https://github.com/folke/todo-comments.nvim)

When reviewing upstream changes, inspect `invalidate`, `_update`, and the
listener installed by `attach` together. Check signs and highlighting after
adding and removing TODOs with multicursors, multiline edits, undo, and
scrolling back to previously hidden lines. Also check edits in two buffers
using the shared timer. Drop the patch when an upstream invalidation pass
coalesces native cascade work and those checks pass with comparable latency.
[Regression fixture](tests/native_multicursor.lua)

### Lean Telescope startup work

[lean-telescope-defer-requires.patch](patches/lean-telescope-defer-requires.patch)
targets lean.nvim 2026.4.1. In that release `lean.setup()` registers the
`lean_abbreviations` and `loogle` Telescope extensions during startup. Requiring
the extensions loaded the picker, actions, finders, and previewer modules
before either picker was used. The patch moves those imports into the picker
functions. Registration stays early so both names still appear in Telescope
command completion, including before a Lean file is open.
[lean.nvim upstream](https://github.com/Julian/lean.nvim)

Review `lua/telescope/_extensions/lean_abbreviations.lua`,
`lua/telescope/_extensions/loogle.lua`, and the extension registration in
`lean.setup()` when upgrading. Test both names in completion for `:Telescope`,
open the abbreviation picker and insert a result, then open Loogle and verify
an empty prompt works. Use `--startuptime` to check whether Telescope actions
or previewers return to the common startup path. Drop the patch when upstream
keeps picker dependencies off that path and preserves the first invocation
and completion behavior.

### Existing Lean infoview patches

- [lean-infoview-goal-limit.patch](patches/lean-infoview-goal-limit.patch)
  caps the goals materialized into infoview widgets. Its default is 100.
  The pinned reproduction uses an unfinished `repeat rw` in Lean 4.34.0,
  where many entries shared one goal ID. Check the actual project toolchain
  and the number of returned entries, rendered widgets, and memory use.
  [Lean issue #14704](https://github.com/leanprover/lean4/issues/14704)
- [lean-infoview-rpc-cancellation.patch](patches/lean-infoview-rpc-cancellation.patch)
  ties requests to their pin, coalesces refreshes for the same pin state, and
  resolves the awaiting task when a request is cancelled. Review cancellation
  completion, late responses, document changes, shared connection handshakes,
  and independent pins when updating. [lean.nvim issue #492](https://github.com/Julian/lean.nvim/issues/492)

[The Nix overrides](default.nix) keep the detailed memory measurements and the
locked GitHub issue guards. A closed issue triggers a review of the pinned
toolchain and patch. The overrides also carry a null-docstring fix and emit
`LeanInfoviewGoTo` for the Helix jumplist. Recheck those substitutions in the
same upgrade. Run [lean_goal_limit.lua](tests/lean_goal_limit.lua),
[lean_rpc_cancellation.lua](tests/lean_rpc_cancellation.lua), and the infoview
jump checks in [motion.lua](tests/motion.lua).

## Other startup and latency changes

- [init.lua](init.lua) enables Neovim's built-in Lua bytecode cache under
  `stdpath('cache')`. Compare both a fresh cache and repeated startup after
  upgrading Neovim, LuaJIT, or the Nix wrapper. [Neovim Lua loader](https://neovim.io/doc/user/lua/#vim.loader.enable())
- [Octo's bootstrap](lua/axelcool1234/octo.lua) initializes Octo on its first
  command, command completion, repository search mapping, or `octo://` read.
  It forwards Ex ranges, arguments, and modifiers to Octo's real command.
  Only prospective Octo buffers are retried while waiting for their review
  metadata. Check a ranged review command, command completion, and direct URI
  opening after an Octo update. The bootstrap relies on Octo installing its
  real command during `setup()`. [Octo upstream](https://github.com/pwntester/octo.nvim)
- [Helix state](lua/axelcool1234/helix/state.lua) forces a statusline refresh when
  the Helix mode label changes. Lualine's own `ModeChanged` event handles
  native mode transitions. Check normal Insert mode and the Helix SELECT
  and INSERT labels when changing the refresh events.
- [jjui](lua/axelcool1234/jjui.lua) uses `vim.async` to fetch the Kitty palette
  before launching the child terminal. Closing the pending tab cancels the
  lookup. Test opening and closing the tab before and after the lookup, and
  launching while a different tab is focused.
- The terminal commands use `jobstart(..., { term = true })` directly. The
  directory picker uses `vim.fs.dir(..., { plain = true })` so names containing
  literal `$` or `~` survive enumeration. Regex selection maps byte offsets
  to rows with `vim.list.bisect`.

## Verification and benchmarking

From the repository root, build the wrapper and run the Lua suite.

```bash
current=$(nix build --no-link --print-out-paths .#neovim)
"$current/bin/nvim" --headless -l wrappers/neovim/tests/run.lua
```

The embedded native-multicursor test starts Neovim with swap files disabled,
like the outer Lua runner and the differential replays.

For Helix parity, set `HELIX_RUNTIME` and use the same Helix executable and
configuration across comparisons. The migration checks used seed 42 with
36 edit cases and 30 macro cases per starting mode. The full invocation
options are in [fuzz.py](tests/differential/fuzz.py).

Run the regex family with `--family regex --cases 36 --start all` for
whole-buffer, line-bounded, and refined selections using consuming patterns
shared with Helix. Seeds 68213 and 10091 cover 216 cases. The Lua regex suite
covers zero-width ranges and their endpoints separately.

Run the native multicursor family with `--family multicursor --cases 40`.
It selects repeated tokens across lines and within a line, rotates the
primary selection, and varies selection direction, Unicode text, indentation,
and line endings. Each case checks the selection setup, the edit, undo, redo,
and second undo against Helix. The Neovim snapshot records buffer edits during
`v:cascading` and checks that no native multicursors remain when the replay
finishes. Post-edit caret positions can differ after opening a line or moving
the caret in Insert mode. Those cases compare text, mode, range count, and
primary index, then check both editors' complete undo positions and each
editor's own redo positions.

Seeds 44017 and 28361 cover 80 multicursor cases and 400 checkpoints. Before
enabling `copyindent`, 21 cases differed because native autoindent converted
source tabs to spaces. Both seeds pass with `copyindent` enabled. Open-line
commands and Insert mode line breaks now copy the source line's whitespace
bytes. `expandtab` still controls the Tab key and newly added indentation.
[Neovim copyindent option](https://neovim.io/doc/user/options/#'copyindent')

Run the jumplist family with `--family jumplist --cases 42 --seed 421125`.
It replays the same `<C-s>`, `<C-o>`, and `<C-i>` mappings in both editors.
Each action prefix checks the active buffer's text, selection direction and
endpoints, cursor positions, primary index, and mode. Fixtures cover counted
navigation, duplicate saves, replacing forward history after going back,
shifting saved positions with Unicode insertion, deleting saved selections,
and jumping between files.
`--save-replays DIR` saves the first differing action and both editor states
for each case. Generated sequences start in Normal mode and stay within the
Helix build's 30-entry limit. The wrapper holds 200 entries per view. The
deletion scenario collapses to the primary selection before jumping so the
checkpoint exercises the saved positions directly.
Seeds 421125 and 97612 matched across 84 cases and 1,009 checkpoints.

Jumping keeps the mode from which the jump was made, including across
buffers. Changing mode at a saved location does not add a duplicate jump.
Run `--family jumplist-mode --cases 20 --seed 54033` to compare backward and
forward jumps when the saved selection and live mode differ. All 40 cases
matched Helix with seeds 54033 and 94201.

Run `--family jumplist-replacement --cases 40 --seed 21397` to compare
forward and backward ranges after a whole-span replacement. The cases
include LF, CRLF, Unicode text, multiple saved selections, multiline
replacements, partial overlaps, undo, and redo. The native regression also
checks adjacent replacements from one `:substitute` command. All 80 cases
with seeds 21397 and 68207 matched Helix. The preceding wrapper differed in
9 of the first 12 cases with seed 21397.
[Differential fuzzer](tests/differential/fuzz.py) ·
[Jumplist tests](tests/jumplist.lua)

Use [benchmark.py](tests/benchmark.py) with exact executable paths from the
builds you want to compare. Build historical wrappers from separate checkouts
with their own `flake.lock`. Keep the pre-change output or a buildable revision
when measuring an incremental change. Use a stock 0.13 release executable for `stock`,
the old Lua multicursor wrapper for `legacy`, and the native Helix wrapper
for `native`. The script sets the legacy backend override used by the early
migration prototype, so an archived old-config wrapper on the same 0.13
binary can join the comparison as another `legacy` row.

```bash
nix shell --impure --expr '
  let pkgs = (builtins.getFlake (toString ./.)).inputs.nixpkgs.legacyPackages.${builtins.currentSystem};
  in pkgs.python3.withPackages (ps: [ ps.msgpack ])
' -c python3 wrappers/neovim/tests/benchmark.py \
  --editor stock stock "$stock_nvim" \
  --editor pre-migration legacy "$old_wrapper/bin/nvim" \
  --editor previous native "$previous_wrapper/bin/nvim" \
  --editor updated native "$current/bin/nvim"
```

The default run interleaves seven fresh headless processes per build and
workload. Startup is measured from process launch to an RPC response after
`VimEnter`, with an empty buffer and with a small text file. The script
primes a separate temporary bytecode cache per build. Add `--cold-startup`
to give each startup measurement a fresh cache. Here, cold refers to the
Lua bytecode cache.

The edit fixture has one `token` per cursor. Stock Neovim receives native
cursor extmarks and configured builds use Helix's normal selection API.
The single-cursor case starts with an ordinary cursor. The harness sends
18 separate Insert-mode keystrokes and waits for each edit to reach the last
cursor. It excludes the first three keystrokes from latency statistics and
checks every resulting line. Escape timing covers returning to Normal mode
and, in configured builds, restoring the Helix selections. The measured
times include RPC overhead. Use a live UI trace for redraw or terminal latency.

Use the same `--editor` arguments with `--regex-matches 500 3000` to
measure regex selection instead. The configured builds time the full Helix
selection command and check the number of resulting selections. Stock
Neovim measures the raw `matchstrlist()` scan of the same fixture.

Use the headless motion fixture to time character search, display columns,
and range normalization. The script checks the result of each timed call.

```bash
"$previous_wrapper/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/motion.lua
"$current/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/motion.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Forward find across 300 lines | 113.17 ms | 0.11 ms |
| Backward find across 300 lines | 87.15 ms | 0.08 ms |
| Unsuccessful find across 300 lines | 119.60 ms | 0.05 ms |
| Adjacent match on a 6,000-cell line | 0.34 ms | 0.25 ms |
| Far match on a 6,001-cell line | 420.37 ms | 0.27 ms |
| Display-column lookup on a 6,000-grapheme line | 603.33 ms | 1.33 ms |
| Normalize 3,000 backward ranges | 7.17 ms | 6.04 ms |

The motion fixture times selection construction through the motion module
with a stub for editor rendering. The full 3,000-match regex selection
command took 100.76 ms before and 100.88 ms after. Run
`--family find --start all --seed 1729 --cases 36` for the 108 Helix comparisons
used for this change. Independent randomized comparisons with the previous
wrapper covered 16,000 find/till motions, 12,000 display columns, and
360 comment edit sequences.

Use the diagnostic fixture to measure the actual `3]d` mapping with 1,200
diagnostics over 1,200 lines. It reports the median of seven trials and skips
opening the float. For diagnostic repeat, pass `separate` to the preceding
wrapper to send 12 single repeats. The current wrapper uses one count of 12
to reach the same destination.

```bash
"$previous_wrapper/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/diagnostics.lua separate
"$current/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/diagnostics.lua
```

The 12-step repeat went from 23.43 ms to 3.23 ms in the matched fixture.

| Selections | Previous | Updated |
| ---: | ---: | ---: |
| 1 | 3.54 ms | 2.57 ms |
| 100 | 200.83 ms | 10.37 ms |

The indexed lookup matched the prior scan in 12,000 randomized probes with
overlapping ranges, duplicate starts, Unicode byte columns, and counts.

Use the line-insert and trim fixtures to benchmark the real mappings in the
previous and current wrappers. Both scripts report seven-trial medians. The
following measurements are from the earlier paste and trim scan changes.

```bash
for fixture in line_inserts trim; do
  "$previous_wrapper/bin/nvim" --headless -l "wrappers/neovim/tests/benchmarks/$fixture.lua"
  "$current/bin/nvim" --headless -l "wrappers/neovim/tests/benchmarks/$fixture.lua"
done
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Paste twice at 300 selections on distinct rows | 9.30 ms | 8.70 ms |
| Paste twice at 600 selections on 30 rows | 18.99 ms | 19.27 ms |
| Same 600-selection paste in Select mode | 39.75 ms | 28.91 ms |
| Add two blank lines at 600 selections on 30 rows | 43.76 ms | 29.68 ms |
| Trim a selection padded with 3,600 spaces | 436.64 ms | 0.56 ms |

The updated normal-mode paste selects all 600 pasted blocks in the shared-row
fixture. The previous wrapper normalized the misplaced ranges into one
selection. The trim scan matched the previous code over 12,000 randomized
ranges, including combining graphemes and blank lines.

After the paste and trim changes, the 500-cursor fixture measured 3.83 ms
per key and 68.89 ms on Escape. The preceding wrapper measured 3.96 ms
and 69.42 ms, the pre-migration wrapper measured 39.76 ms and 57.36 ms,
and stock 0.13 measured 0.74 ms and 8.76 ms.

The paragraph benchmark times real mappings after setting up the selections.
It reports seven-trial medians. Textobject repetition checks resolve the
current selection's tracking extmarks once per command, including when there
are many selections in one paragraph.

```bash
"$previous_wrapper/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/paragraph.lua separate
"$current/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/paragraph.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| `]p` from 300 heads in a 2,400-line paragraph | 280.49 ms | 11.27 ms |
| `mip` from 300 heads in a 2,400-line paragraph | 701.64 ms | 12.18 ms |
| `]p` near the top of a 10,000-line file | 0.59 ms | 0.56 ms |

The separate 500-cursor Insert-mode fixture was run again against the same
comparison builds. Median key latency was 0.72 ms in stock 0.13, 38.52 ms in
the pre-migration wrapper, 3.76 ms before the paragraph changes, and 3.78 ms
after them. Escape measured 8.77 ms, 54.63 ms, 67.49 ms, and 66.87 ms,
respectively.

The vertical-selection fixture reports seven-trial medians through real mappings.

```bash
"$previous_wrapper/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/vertical_selection.lua
"$current/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/vertical_selection.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Add 120 cursors with `120C` | 377.26 ms | 3.50 ms |
| Clone past 2,399 short rows | 5.02 ms | 2.19 ms |
| Clone to the next row | 0.16 ms | 0.15 ms |
| Split 900 selected rows with 6,000-cell endpoint lines | 136.49 ms | 23.43 ms |

In the separate 500-cursor Insert-mode fixture, median key latency was
0.72 ms in stock 0.13, 38.96 ms in the pre-migration wrapper, and 3.75 ms
both before and after the vertical-selection changes. Escape latency was
9.01 ms, 56.33 ms, 68.67 ms, and 69.98 ms, respectively.

The Insert-entry fixture times the real mappings through Escape after
setting up the selections. It checks the final text and number of cursors
and reports seven-trial medians.

```bash
"$previous_wrapper/bin/nvim" --headless -n -l wrappers/neovim/tests/benchmarks/line_boundary_insert.lua
"$current/bin/nvim" --headless -n -l wrappers/neovim/tests/benchmarks/line_boundary_insert.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| `I` with 600 selections on one row | 488.15 ms | 64.57 ms |
| `A` with selections on 160 distinct rows | 15.22 ms | 12.87 ms |
| `i` with 160 distinct selections on one row | 92.49 ms | 90.18 ms |

The separate 500-cursor typing fixture measured 3.71 ms per key after the
Insert planning changes, 3.66 ms in the previous wrapper, 37.72 ms in the
pre-migration wrapper, and 0.70 ms in stock Neovim 0.13.

The case fixture times the real mappings after selection setup, verifies
the resulting text and selection count, and reports seven-trial medians.

```bash
"$previous_wrapper/bin/nvim" --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/selection_case.lua
"$current/bin/nvim" --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/selection_case.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Toggle 7,700 mixed-width graphemes | 989.46 ms | 1.29 ms |
| Uppercase 600 selections with 30 changes | 35.67 ms | 30.52 ms |

In the separate 500-cursor typing comparison, median key latency was
0.77 ms in stock Neovim 0.13, 39.69 ms in the pre-migration wrapper,
and 3.80 ms both before and after the case changes.

The `gf` fixture times the real mapping with an in-process URL opener
that verifies the extracted URL. Seven-trial medians cover the scan and
dispatch through the mapping.

```bash
"$previous_wrapper/bin/nvim" --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/file_targets.lua
"$current/bin/nvim" --headless -n -i NONE -l wrappers/neovim/tests/benchmarks/file_targets.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| URL near the end of a 6,000-byte line | 160.76 ms | 5.10 ms |
| Cursor near the start of a long URL | 2.55 ms | 2.97 ms |
| Cursor in the middle of a long URL | 43.88 ms | 2.88 ms |

In the separate 500-cursor typing comparison, median key latency was
0.74 ms in stock Neovim 0.13, 38.67 ms in the pre-migration wrapper,
3.77 ms in the previous wrapper, and 3.59 ms after the `gf` changes.

The replacement fixture times `r界` after selecting mixed-width text.
The merge fixture exercises the shared grapheme-count cache through
a separate real mapping. Both report seven-trial medians and check the
resulting selections.

```bash
for fixture in replace selection_merge; do
  "$previous_wrapper/bin/nvim" --headless -n -i NONE -l "wrappers/neovim/tests/benchmarks/$fixture.lua"
  "$current/bin/nvim" --headless -n -i NONE -l "wrappers/neovim/tests/benchmarks/$fixture.lua"
done
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Replace 600 selections on one row | 630.67 ms | 154.92 ms |
| Replace 160 selections on distinct rows | 5.72 ms | 5.07 ms |
| Merge 1,800 adjacent graphemes | 269.31 ms | 56.87 ms |

In the separate 500-cursor typing comparison, median key latency was
0.73 ms in stock Neovim 0.13, 37.96 ms in the pre-migration wrapper,
3.60 ms in the previous wrapper, and 3.71 ms after these changes.

The grapheme-offset and transaction-coordinate changes use the same
replacement and merge fixtures. The motion fixture also measures repeated
display-column lookups on a long Unicode line.
[Motion benchmark](tests/benchmarks/motion.lua)

| Workload | Before offset changes | After offset changes |
| --- | ---: | ---: |
| Replace 600 selections on one row | 151.70 ms | 74.96 ms |
| Replace 160 selections on distinct rows | 4.49 ms | 4.45 ms |
| Merge 1,800 adjacent graphemes | 54.95 ms | 7.90 ms |
| Display column lookup on a long Unicode line | 1.29 ms | 0.78 ms |

In the separate 500-cursor typing comparison, median key latency was
0.71 ms in stock Neovim 0.13, 36.67 ms in the pre-migration wrapper,
3.63 ms in the previous wrapper, and 3.56 ms after the offset changes.

The replacement fixture also times 600 touching inputs on one line.
Helix and the updated wrapper produce two result ranges in that fixture.
The previous wrapper merged them into one. Seven-trial medians were
27.05 ms before and 27.52 ms after the mapping change. With 600 separated
inputs, the same fixture measured 70.65 ms and 71.94 ms respectively.

For 500-cursor typing, the same comparison measured 0.73 ms per key in
stock Neovim 0.13, 35.32 ms in the pre-migration wrapper, 3.58 ms in the
previous wrapper, and 3.53 ms after the replacement-selection changes.

The multiline selection and register-edit pass adds a CRLF replacement
and black-hole-register deletion to the same fixture. Replacing 300
touching cells with CRLF now produces Helix's two result ranges.

| Seven-trial median | Previous | Updated |
| --- | ---: | ---: |
| Replace 300 touching cells with CRLF | 7.87 ms | 4.29 ms |
| Replace 600 touching cells on one row | 27.45 ms | 23.73 ms |
| Replace 600 separated selections on one row | 75.96 ms | 70.39 ms |
| Delete 600 separated selections on one row | 36.05 ms | 32.85 ms |

At 500 cursors, the separate typing fixture measured 0.71 ms per key in
stock Neovim 0.13, 35.03 ms in the pre-migration wrapper, 3.60 ms in the
previous wrapper, and 3.67 ms after these changes.

The linewise fixture reports seven-trial medians through the real mappings.

```bash
"$previous_wrapper/bin/nvim" --headless -n -l wrappers/neovim/tests/benchmarks/linewise.lua
"$current/bin/nvim" --headless -n -l wrappers/neovim/tests/benchmarks/linewise.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Shift 160 disjoint lines by 20 levels | 35.38 ms | 7.45 ms |
| Extend 800 ranges to the same line's bounds | 235.46 ms | 68.30 ms |

At 500 cursors, median Insert-mode key latency was 0.73 ms in stock 0.13,
38.89 ms in the pre-migration wrapper, 3.59 ms in the previous wrapper, and
3.87 ms after these changes. Escape measured 8.68 ms, 54.18 ms, 67.46 ms,
and 67.84 ms, respectively.

The filtering and merge benchmarks time the real mappings after selection
setup. The filter fixture supplies the pattern to the prompt. Both scripts
check the resulting selections and report seven-trial medians.

```bash
for fixture in regex_filter selection_merge; do
  "$previous_wrapper/bin/nvim" --headless -l "wrappers/neovim/tests/benchmarks/$fixture.lua"
  "$current/bin/nvim" --headless -l "wrappers/neovim/tests/benchmarks/$fixture.lua"
done
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Keep one selection containing 3,000 matches | 953.22 ms | 3.00 ms |
| Remove using an absent match in one long line | 3.14 ms | 2.97 ms |
| Keep 300 selections containing 12 matches each | 39.47 ms | 18.64 ms |
| Merge 1,800 adjacent graphemes | 2,620.55 ms | 296.66 ms |

The full `s` command measured 110.96 ms before and 112.88 ms after these
changes for 3,000 matches. Stock Neovim's raw `matchstrlist()` scan took
3.89 ms on the same fixture. The 500-cursor Insert-mode fixture measured
3.84 ms per key after the changes, 4.06 ms in the previous wrapper,
39.98 ms in the pre-migration wrapper, and 0.74 ms in stock 0.13.

Use the layout fixture to time the real alignment, join, and rotation mappings.
Each result is the median of seven headless runs after selection setup.

```bash
"$previous_wrapper/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/layout.lua
"$current/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/layout.lua
```

| Workload | Previous | Updated |
| --- | ---: | ---: |
| Align 100 rows with five selections each | 41.76 ms | 20.35 ms |
| Align 350 rows with 750 selections on the last row | 645.67 ms | 213.56 ms |
| Join 500 lines | 37.68 ms | 5.28 ms |
| Rotate 1,100 selections by 540 | 117.28 ms | 50.95 ms |

In 600 randomized comparisons to the previous wrapper, 522 matched
through editing, undo, and redo. The other 78 differed only in which
inserted separator was primary after `Alt-J` or its redo.

After the layout and rotation changes, the 500-cursor fixture measured
3.75 ms per key and 66.46 ms on Escape. The preceding wrapper measured
3.82 ms and 66.78 ms, the pre-migration wrapper measured 38.17 ms and 53.51 ms,
and stock 0.13 measured 0.71 ms and 8.58 ms.

After the search and diagnostic changes, the seven-trial 500-cursor fixture
measured 3.87 ms per key and 70.09 ms on Escape. The preceding wrapper
measured 4.05 ms and 69.87 ms, the pre-migration wrapper measured 38.51 ms
and 55.94 ms, and stock 0.13 measured 0.73 ms and 8.89 ms.

In the seven-trial 500-cursor run, the updated wrapper measured 4.02 ms per
key and 73.35 ms on Escape. The preceding wrapper measured 4.13 ms and
71.45 ms, the pre-migration wrapper measured 41.32 ms and 58.92 ms, and stock
0.13 measured 0.74 ms and 9.01 ms.

Compare jump tracking in two configured builds with the same headless Lua
fixture. It fills a single window's 200-entry list and reports medians for 11
pushes, 11 backward-and-forward pairs, and five picker item builds.

```bash
"$previous_wrapper/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/jumplist.lua
"$current/bin/nvim" --headless -l wrappers/neovim/tests/benchmarks/jumplist.lua
```

| Ranges per jump | Push before / after | Back and forward before / after | Build picker items before / after |
| ---: | ---: | ---: | ---: |
| 1 | 1.20 / 0.06 ms | 2.20 / 0.08 ms | 2.85 / 1.44 ms |
| 24 | 19.98 / 0.87 ms | 40.41 / 1.41 ms | 40.05 / 20.77 ms |

These timings cover the Lua jumplist operations, including selection
resolution. The fixture stores Unicode text and does not open a picker or
redraw a terminal.

After the jumplist and formatter changes, the 500-cursor Insert fixture
measured 4.11 ms per key and 71.09 ms on Escape. The immediately preceding
0.13 wrapper measured 4.09 ms and 71.45 ms. The pre-migration wrapper
measured 40.28 ms and 58.82 ms. Stock 0.13 measured 0.77 ms and 9.29 ms.
Each build ran seven trials.

### December 2026 comparison

Medians in milliseconds from the headless comparison. The previous 0.13
wrapper already had native multicursors and both cascade batching patches.
The last column adds the startup deferrals, bytecode cache, and statusline
refresh change. The old-wrapper-on-0.13 column isolates the configuration
change from the Neovim version change.

| Workload | Stock 0.13 | Old wrapper 0.12.6 | Old config on 0.13 | Previous 0.13 wrapper | Updated 0.13 wrapper |
| --- | ---: | ---: | ---: | ---: | ---: |
| Empty startup, warm | 9.03 | 160.83 | 167.30 | 164.24 | 88.43 |
| Text-file startup, warm | 13.88 | 177.84 | 185.38 | 181.69 | 104.90 |
| Enter Insert, 1 cursor | 0.27 | 14.98 | 17.40 | 16.26 | 8.68 |
| Type a key, 1 cursor | 0.16 | 1.69 | 1.62 | 1.40 | 1.28 |
| Type a key, 500 cursors | 0.72 | 37.62 | 37.07 | 4.16 | 3.56 |
| Escape, 500 cursors | 9.19 | 54.57 | 51.06 | 68.58 | 66.18 |
| Type a key, 1,000 cursors | 1.23 | 72.61 | 71.97 | 5.90 | 6.34 |
| Escape, 1,000 cursors | 16.54 | 105.53 | 109.24 | 146.35 | 125.87 |

With a fresh Lua cache the updated wrapper reached empty-buffer readiness
in 133.39 ms. The immediate repeat was 90.62 ms. Native multicursors lower
per-key latency substantially for large selections. Escape still includes
the final replay and listener work, which can make it slower than the old
Lua path. Evaluate typing and Escape independently when testing a replacement.

The earlier batching pass used the full wrapper on both sides. Compared
with native 0.13 before the listener and Helix bookkeeping changes, median
Escape fell from 123.93 ms to 71.73 ms at 500 cursors and from 250.72 ms to
149.03 ms at 1,000 cursors. The indexing counts in the cmp-buffer section
come from a separate instrumented run.
