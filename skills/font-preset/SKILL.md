---
name: font-preset
description: Add, configure, or validate fonts in this dotfiles repo's `fonts/` catalog, including package paths, font roles, face weights, and OpenType ligatures in Kitty and Fontconfig.
metadata:
  short-description: Maintain the dotfiles font catalog
---

# Font Catalog

## Catalog and consumers

- `fonts/default.nix` discovers the font data files. Each entry is available as
  `self.fontCatalog.<entry>` in modules and under `nix eval .#fontCatalog`.
- Use pure data in `fonts/<entry>.nix`. Put selectable families in `variants`
  with a runtime `family`, a nixpkgs `packageAttrPath` list, and any applicable
  `size` and default `features`. Keep reusable face names in the entry's
  `styles` and named OpenType settings in `featureSets`. See
  `fonts/intel-one-mono.nix` for a family with multiple weights and feature groups.
- `defaults.nix` types the `ui`, `monospace`, `terminal`, `emoji`, and `symbols`
  roles under `preferences.defaults.fonts`. When the user asks to select a
  default, change the relevant role in `selectedFonts`. Other modules can pick
  a variant or individual settings directly from `self.fontCatalog`. The Fonts
  section of `README.md` shows a role override.
- `modules/features/fonts.nix` installs the packages for the selected roles and
  deduplicates their package paths. Modules that need an additional font can
  add its package to `fonts.packages`. The Fontconfig rules use catalog feature
  defaults, with `monospace` and then `ui` taking precedence for the same family.
- `wrappers/kitty/default.nix` applies `terminal.features` independently using
  Kitty's inline font spec. Assign catalog face strings to
  `terminal.styles.regular`, `bold`, `italic`, or `boldItalic` for explicit face
  selection. Unspecified styles use Kitty's automatic selection. An explicit
  regular style takes precedence over the variant's optional `postscriptName`.

## Verify the packaged font

Resolve package paths against the flake's locked nixpkgs input. This example
builds the Ioskeley Mono terminal variant and lists its installed font files.

```bash
font_nixpkgs=$(nix eval --raw --impure --expr '(builtins.getFlake (toString ./.)).inputs.nixpkgs.outPath')
font_out=$(nix build --no-link --print-out-paths "${font_nixpkgs}#ioskeley-mono.term")
find "$font_out" -type f \( -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' \)
```

Use `fc-scan` on the installed files for exact family and style names and for
any PostScript name needed for Kitty matching. For collections, check the
matching face in the output.

```bash
fc-scan --format '%{family}\t%{style}\t%{postscriptname}\n' /path/to/font.ttf
```

Check upstream documentation and the packaged version before adding feature
tags. Preserve tag case and store feature lists in HarfBuzz syntax such as
`[ "+ss01" "+ss03" ]`.
For broad ligature support, enable compatible optional substitutions together
and expose competing forms as choices. Iosevka and Ioskeley Mono use the
discretionary set as their general default and expose language-specific sets
separately. Inspect OpenType tables with FontTools or compare representative
sequences with `hb-shape` to confirm that the requested features change shaping.

## Validate the change

Use the checks that exercise the edited path.

```bash
nix eval --json .#fontCatalog.intel-one-mono
nix eval --json .#nixosConfigurations.legion.config.fonts.packages --apply 'map (font: font.name)'
nix eval --json .#nixosConfigurations.legion.config.fonts.fontconfig.defaultFonts
```

For new files that Git-backed flake evaluation cannot see yet, use
`"path:$PWD#…"`. For desktop feature changes, check the generated Fontconfig
rule and use `fc-match` with the relevant font packages and configuration to
verify the selected family and its `fontfeatures`.

For Kitty changes, run the build below and inspect `kitty.conf` in the output.
Exercise the changed variant when the active default uses a different font.
Check the resolved face and shaping, including bold and italic when relevant.

```bash
nix build --no-link --print-out-paths .#packages.x86_64-linux.kitty
```

If an unrelated wrapper dependency blocks the full build, validate the Kitty
module in isolation and report the blocker.
