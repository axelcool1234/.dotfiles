# Neovim Helix motion behavior

## Selections and movement

For surround commands, snapshot all ranges before editing and apply the changes
through one transaction. After `ms<char>`, preserve the Helix selection landing
behavior around the inserted delimiters. Clone commands such as `C` and
`<A-C>` retain the original ranges and step by the full height of each range
so the copies can stay disjoint. For vertical movement,
preserve each range's preferred display column across short or wide-character
lines. Collapsing a selection with `;` resets the goal to the current column.

A present final newline is selectable and yankable. From the text on the
last line, `f<ret>` selects through it, `;` collapses to the newline cell,
and `y` yanks that cell. On LF files, `% s\n<ret>` visibly selects the newline
markers throughout the file, including the final one.

## Matching and surrounds

Prefer the innermost pair containing the cursor for syntax-backed matching.
In Lua's `(values[2])[1]`, `mm` from `values` goes to the enclosing `)`.
`mm` also pairs the dollars of a parsed Typst math expression. Tree-sitter
can disambiguate explicit same-character pairs from either delimiter. Match
and edit whole delimiter tokens in Lua long strings, Python strings, Rust
raw strings, and Nix interpolations and indented strings. Count each pair
once, including when surrounded by another pair.

## Tree-sitter navigation

`<A-n>` and `<A-p>` include punctuation in syntax sibling selection.
`]z` and `[z` navigate named siblings. Use the entire current selection to
find its syntax node for sibling, child, and parent boundary commands.
In Select mode, textobject navigation extends from the current anchor.
`<A-o>` expands through the active injected language before its host.
Preserve half-open range direction even when the anchor and cursor occupy
the same grapheme.

Textobjects use queries from the pinned Helix revision when compatible with
Neovim's grammar. Rust `maT` includes `#[test]` with the function so deleting
the test also removes its annotation.

## Intentional differences

These decisions apply when comparing against the pinned Helix version. Use the
starting selection and actual target to identify the behavior in a replay.

### Search registers

- `s` makes the register it writes the active search register in Neovim.
  On `alpha beta alpha beta`, run `"a/alpha<ret>`, then `% sbeta<ret>`.
  Both editors keep `alpha` in register `a` and write `beta` to `/`.
  Neovim's `n` and `N` follow `beta` because `s` made `/` active. Helix
  continues searching for `alpha` because the earlier `/` command left `a`
  active. The Neovim behavior is intentional. An explicit `"an` or `"aN`
  still uses the pattern in `a`.

### Append at EOF

- `a` preserves an unterminated final line in Neovim. With `AX1` and `AX2`
  on separate lines and no trailing newline, `% sAX[0-9]+<ret> a!<esc>`
  appends `!` to both selections. Helix also adds a final line ending when
  the last selection reaches EOF. Neovim can append there while preserving
  the file's ending. The edit fuzzer checks that each editor undoes back to
  the original bytes and redoes its own append.

### Counted matching

- Count real enclosing pairs with syntax available. In
  `{ xs = [ { a = 1; } { b = 2; } { c = 3; } ]; }`, start on the opening
  brace of `{ b = 2; }`. `2mi{` selects the inside of the outer attribute set
  in Neovim. Helix selects the span inside the inner opening brace and the
  outer closing brace. Both boundaries of the textobject should come from the
  same pair.
- When the current selection already covers a whole pair, count from the next
  enclosing pair. In `lib.pipe xs [ (f x) (f y) ]`, start on the `(` of
  `(f x)` and run `v mm 2mim`. Neovim leaves `(f x)` selected because only
  one larger pair remains. Helix selects the inside of the containing list.
  An unavailable depth leaves the existing selection intact. See
  `wrappers/neovim/tests/match.lua` for count and repeated expansion coverage.

### Primary sibling selection

- `<A-a>` keeps the originally selected sibling primary when that sibling is
  part of the result. From the `h` in `[Winget](https://example.org/)`,
  `<A-o> <A-a>` selects the label and destination in both editors. Neovim
  keeps the destination primary. Helix makes the label primary. Keeping focus
  on the originating node lets the next primary-only action continue from the
  same place. See the sibling and child selection case in
  `wrappers/neovim/tests/parity.lua`.

### Navigation at an edge

- A textobject jump with no target keeps the existing range, cursor, and
  direction. In `void f(int x) { auto f = [&x] { return x; }; }`, start on
  the `[` and run `<A-o> [f`. Neovim keeps the forward selection of `[&x]`.
  Helix reverses the same span. In a Markdown table, `[c` on `✓` with no
  preceding comment also reverses the range in Helix. A later `<A-a>` inherits
  the direction preserved by the missed jump.
- `<A-p>` at the first Markdown heading keeps the current selection when no
  previous sibling exists. Helix can select the entire document there. The
  same difference occurs on the first text node in Typst, where `<A-p> d`
  can delete the whole document in Helix. Keep the current selection when
  traversal finds no sibling. Use `<A-o>` to expand to an ancestor.
- In the Lean fixture, `<A-n>` from the comment before the final expression
  in a definition selects that expression in Neovim. Helix can select the
  entire file there. Prefer moving to the expression over expanding the scope.

### Shrinking a selection

- `<A-i>` restores the previous range after `<A-o>`. Without expansion
  history, it can shrink to a child wholly inside the current selection.
  A lone cursor stays on its current cell. In a Lean `let values := …`
  declaration, starting on the `l` of `let` and pressing `<A-i>` can select
  `values` in Helix. Neovim keeps `l` selected so a shrink command never
  grows the range or moves it to an unrelated token.

### Expanding incomplete syntax

- `Alt-o` grows only to a node containing the full current range. In YAML
  with `a: [1, 2` followed by `b: later`, start inside `later`. Helix can
  select just the first line because its parse ends before the cursor.
  Neovim selects a recovery node that still contains `later`.
