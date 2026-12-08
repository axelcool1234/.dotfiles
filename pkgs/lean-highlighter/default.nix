{
  lib,
  pkgs,
  selfPkgs,
  ...
}:
let
  parserExtension = if pkgs.stdenv.hostPlatform.isDarwin then "dylib" else "so";
  fallbackTools = [
    pkgs.elan
  ]
  ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    pkgs.wl-clipboard
    pkgs.coreutils
  ];
in
pkgs.stdenv.mkDerivation {
  pname = "lean-highlighter";
  version = "0.1.0";

  meta.mainProgram = "lean-highlight";

  src = ./.;

  nativeBuildInputs = [
    pkgs.jq
    pkgs.makeWrapper
  ];

  installPhase = ''
    mkdir -p $out/share/tree-sitter
    mkdir -p $out/share/tree-sitter/tree-sitter-lean
    cp -r ${selfPkgs.treesitter-grammar-lean.src}/* $out/share/tree-sitter/tree-sitter-lean/
    mkdir -p $out/share/tree-sitter/lib
    ln -s ${selfPkgs.treesitter-grammar-lean}/parser/lean.so $out/share/tree-sitter/lib/lean.${parserExtension}

    mkdir -p $out/share/tree-sitter/tree-sitter-lean/queries
    cp highlights.scm $out/share/tree-sitter/tree-sitter-lean/queries/highlights.scm

    jq '.grammars[0].highlights = "queries/highlights.scm"' "$out/share/tree-sitter/tree-sitter-lean/tree-sitter.json" > "$out/share/tree-sitter/tree-sitter-lean/tree-sitter.json.tmp"
    mv "$out/share/tree-sitter/tree-sitter-lean/tree-sitter.json.tmp" "$out/share/tree-sitter/tree-sitter-lean/tree-sitter.json"

    install -Dm644 highlighter.py "$out/libexec/highlighter.py"

    ${pkgs.python3}/bin/python3 "$out/libexec/highlighter.py" \
      --print-tree-sitter-config "$out/share/tree-sitter" > \
      $out/share/tree-sitter/config.json

    makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/lean-highlight" \
      --add-flags "-u $out/libexec/highlighter.py" \
      --prefix PATH : "${pkgs.tree-sitter}/bin" \
      --suffix PATH : "${lib.makeBinPath fallbackTools}"
  '';
}
