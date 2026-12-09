import json
import os
import re
import stat
import sys
import tempfile
import warnings
from pathlib import Path

from tree_sitter import Language, Parser
from tree_sitter_kdl import language


def named_nodes(parent):
    for node in parent.named_children:
        if node.type != "node" or any(child.type == "node_comment" for child in node.children):
            continue
        identifier = next(child for child in node.named_children if child.type == "identifier")
        name = identifier.text.decode()
        raw = re.fullmatch(r'r(#*)"(.*)"\1', name, re.DOTALL)
        if raw:
            name = raw[2]
        elif name.startswith('"'):
            name = re.sub(r"\\u\{([0-9a-fA-F]+)\}", lambda char: chr(int(char[1], 16)), name[1:-1])
        yield name, node, identifier


def parse_config(config):
    # The packaged grammar currently exposes its language as an integer.
    with warnings.catch_warnings():
        warnings.filterwarnings("ignore", message="int argument support is deprecated")
        parser = Parser(Language(language()))
    root = parser.parse(config).root_node
    if root.has_error:
        raise ValueError("could not parse config.kdl")
    return root


def with_font(config, settings):
    root = parse_config(config)

    # Edit only the font arguments and preserve other settings and comments.
    terminal = next(
        ((node, identifier) for name, node, identifier in named_nodes(root) if name == "terminal"),
        None,
    )
    pending = {
        key: b"".join(b" " + json.dumps(value, ensure_ascii=False).encode() for value in values)
        for key, values in settings.items()
    }

    def lines():
        return b"".join(b"\n    " + key.encode() + value for key, value in pending.items())

    def block():
        return b"terminal {" + lines() + b"\n}\n"

    if terminal is None:
        return (config.rstrip(b"\n") + b"\n\n" if config else b"") + block()

    terminal, identifier = terminal
    children = terminal.child_by_field_name("children")
    if children is None:
        position = identifier.end_byte
        return config[:position] + b" {" + lines() + b"\n}" + config[position:]
    if any(child.type == "node_children_comment" for child in children.children):
        # Keep a commented-out children block intact. Zellij reads the first
        # terminal node, so give it an active block before the commented one.
        return config[:terminal.start_byte] + block() + config[terminal.start_byte:]

    edits = []
    for name, node, identifier in named_nodes(children):
        if name in pending:
            fields = [child for child in node.named_children if child.type == "node_field"]
            end = fields[-1].end_byte if fields else identifier.end_byte
            edits.append((identifier.end_byte, end, pending.pop(name)))
    if pending:
        position = children.start_byte + 1
        newline = b"" if config[position:position + 1] == b"\n" else b"\n"
        edits.append((position, position, lines() + newline))

    for start, end, data in sorted(edits, reverse=True):
        config = config[:start] + data + config[end:]
    return config


def with_scrollback(config, editor, dispatcher):
    root = parse_config(config)

    def nodes(parent):
        return named_nodes(parent) if parent is not None else ()

    def find(parent, name):
        return next((node for key, node, _ in nodes(parent) if key == name), None)

    def children(node):
        return node.child_by_field_name("children") if node is not None else None

    def fields(node):
        return [child for child in node.named_children if child.type == "node_field"] if node is not None else []

    keybinds = find(root, "keybinds")
    keymap = children(keybinds)
    scroll = find(keymap, "scroll")
    scroll_keys = children(scroll)
    binding = next(
        (node for key, node, _ in nodes(scroll_keys)
         if key == "bind" and [field.text for field in fields(node)] == [b'"e"']),
        None,
    )
    actions = children(binding)
    action = find(actions, "EditScrollback")
    if action is None:
        # Update our dispatcher path after a rebuild and preserve custom Run
        # bindings. Nix changes the store path whenever the dependencies change.
        action = next(
            (node for key, node, _ in nodes(actions) if key == "Run"
             and any(re.fullmatch(rb'"/nix/store/[^/"]+-zellij-scrollback"', field.text)
                     for field in fields(node))),
            None,
        )

    dispatch = b"Run " + json.dumps(dispatcher).encode() + b" { background true; }"
    edits = []
    if action is not None:
        # Keep the binding's existing return to the prior mode.
        last = children(action) or action.named_children[-1]
        edits.append((action.start_byte, last.end_byte, dispatch))
    else:
        # Only supply a binding when it would otherwise come from a built-in
        # preset. Custom assignments, unbinds and full keymaps take precedence.
        overrides = [field.text for field in fields(keybinds) + fields(scroll)]
        key_actions = list(nodes(keymap)) + list(nodes(scroll_keys))
        if any(re.fullmatch(rb"clear-defaults\s*=\s*true", field) for field in overrides) or any(
            name in ("bind", "unbind") and any(field.text == b'"e"' for field in fields(node))
            for name, node, _ in key_actions
        ):
            return config
        preset = next((field.split(b"=", 1)[1].strip() for field in overrides if re.match(rb"preset\s*=", field)), b'"default"')
        if preset not in (b'"default"', b'"unlock-first"'):
            return config
        mode = b"locked" if preset == b'"unlock-first"' else b"normal"
        colored = b'bind "e" { ' + dispatch + b'; SwitchToMode "' + mode + b'"; }'
        if scroll_keys is not None:
            position = scroll_keys.start_byte + 1
            edits.append((position, position, b"\n        " + colored + b"\n"))
        elif keymap is not None:
            position = keymap.start_byte + 1
            edits.append((position, position, b"\n    scroll {\n        " + colored + b"\n    }\n"))
        elif keybinds is None:
            edits.append((len(config), len(config), b"\nkeybinds {\n    scroll {\n        " + colored + b"\n    }\n}\n"))
        else:
            return config

    scrollback_editor = find(root, "scrollback_editor")
    editor_value = json.dumps(editor, ensure_ascii=False).encode()
    if scrollback_editor is None:
        edits.append((0, 0, b"scrollback_editor " + editor_value + b"\n\n"))
    else:
        for value in fields(scrollback_editor)[:1]:
            edits.append((value.start_byte, value.end_byte, editor_value))

    for start, end, data in sorted(edits, reverse=True):
        config = config[:start] + data + config[end:]
    return config


def apply_config(path, settings):
    path = path.resolve()
    path.parent.mkdir(parents=True, exist_ok=True)
    original = path.read_bytes() if path.exists() else b""
    updated = with_font(original, settings["font"])
    if settings["scrollback_editor"] is not None:
        updated = with_scrollback(updated, settings["scrollback_editor"], settings["scrollback_action"])
    if updated == original:
        return

    # Publish a complete config so Zellij's file watcher can reload it safely.
    with tempfile.TemporaryDirectory(prefix=".zellij-config-", dir=path.parent) as directory:
        staged = Path(directory) / path.name
        staged.write_bytes(updated)
        if path.exists():
            staged.chmod(stat.S_IMODE(path.stat().st_mode))
            if path.read_bytes() != original:
                raise ValueError("config.kdl changed while applying settings")
        staged.replace(path)


if __name__ == "__main__":
    config_home = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    config_path = Path(sys.argv[2]) if len(sys.argv) > 2 else config_home / "zellij" / "config.kdl"
    try:
        apply_config(config_path, json.loads(sys.argv[1]))
    except (OSError, ValueError) as error:
        sys.exit(f"Zellij config: {config_path}: {error}")
