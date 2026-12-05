# Neovim Helix motion behavior

## Selections and movement

For surround commands, snapshot all ranges before editing and apply the changes
through one transaction. After `ms<char>`, preserve the Helix selection landing
behavior around the inserted delimiters. For clone commands such as `C` or
`<A-c>`, retain the original ranges and append clones. For vertical movement,
preserve each range's preferred display column across short or wide-character
lines. Collapsing a selection with `;` resets the goal to the current column.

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

## Intentional differences

These decisions apply when comparing against the pinned Helix version. Use the
starting selection and actual target to identify the behavior in a replay.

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
  previous sibling exists. Helix can select the entire document there. A
  sibling motion stays within its sibling scope. Use `<A-o>` to expand to
  an ancestor.
