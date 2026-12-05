#!/usr/bin/env python3
"""Compare generated motion sequences against the Helix integration binary."""

import argparse
from collections import Counter
from dataclasses import asdict, dataclass, replace
import json
from pathlib import Path
import random
import re
import shutil
from string import ascii_letters
import subprocess
import sys
import tempfile

from corpus import LANGUAGES, select_site, syntax_landmarks, tracked_sources
from sources import DELIMITED_EXAMPLES, SOURCES, omit_closer, synthesize


MOTIONS = {
    "word": ("w", "e", "b", "W", "E", "B"),
    "find": ("f", "t", "F", "T"),
    "lines": ("x", "X", "j", "k", "C"),
    "vertical": ("h", "j", "k", "l"),
    "brackets": ("mm", "mim", "mam", "mi", "ma", "mdm", "mrm"),
    "treesitter": (
        "<A-o>", "<A-i>", "<A-I>", "<A-p>", "<A-n>", "<A-e>", "<A-b>", "<A-a>",
        "[f", "]f", "[a", "]a", "[c", "]c",
        "mif", "maf", "mia", "maa", "mic", "mac",
    ),
}
SELECTION_ACTIONS = ("v", "<A-;>", ";")
FRAGMENTS = ("alpha", "b", "a_b", "éclair", "é", "∀", "パー", "👩‍💻", "...")
SEPARATORS = (" ", "  ", "\t", ".!", "-", "")
STARTS = ("fresh", "typed", "multi")
UNDO_ROUNDTRIP = ("u", "U", "u")
HISTORY_TAIL = ("d", *UNDO_ROUNDTRIP)
EDIT_REPLACEMENTS = {
    "d": lambda match: "",
    "r界": lambda match: "界" * len(match[0]),
    "i界x<backspace>é<esc>": lambda match: "界é" + match[0],
    "a界<esc>": lambda match: match[0] + "界",
    "c界<esc>": lambda match: "界",
    "yp": lambda match: match[0] * 2,
    "yP": lambda match: match[0] * 2,
}
EDIT_ROTATIONS = ("<A-)>", "<A-(>")
EDIT_TARGET = "AX[0-9]+"
EDIT_SELECTION_VARIANTS = ((), ("<A-;>",), (")",), ("<A-;>", ")"))
SYMMETRIC = "\"'$`"
PAIRS = (
    ("()", "("), ("[]", "["), ("{}", "{"), ("<>", "<lt>"), ("⟨⟩", "⟨"),
    *((char, char) for char in SYMMETRIC),
)
PAIR_KEYS = {char: key for pair, key in PAIRS for char in pair}
PAIRS_BY_KEY = {key: pair for pair, key in PAIRS}
ENDPOINT_COMMANDS = {"mm", "mim", "mam", "mdm"} | {
    prefix + key for prefix in ("mi", "ma", "mrm") for key in PAIRS_BY_KEY
}
BRACKET_PATTERN = re.compile("[" + re.escape("".join(PAIR_KEYS)) + "]")
PROJECT_MARKERS = {
    ".c": ("compile_flags.txt", "-std=c17\n"),
    ".cpp": ("compile_flags.txt", "-std=c++20\n"),
    ".cc": ("compile_flags.txt", "-std=c++20\n"),
    ".cxx": ("compile_flags.txt", "-std=c++20\n"),
    ".lua": (".luarc.json", "{}\n"),
    ".ts": ("tsconfig.json", "{}\n"),
    ".tsx": ("tsconfig.json", '{"compilerOptions":{"jsx":"preserve"}}\n'),
    **dict.fromkeys((".js", ".jsx", ".mjs", ".cjs"), ("jsconfig.json", "{}\n")),
    ".lean": ("lakefile.toml", 'name = "ReplayFixture"\n'),
    ".py": ("pyproject.toml", '[project]\nname = "replay-fixture"\nversion = "0.1.0"\n'),
    ".nix": ("flake.nix", "{ outputs = { self }: {}; }\n"),
}


@dataclass(frozen=True)
class Case:
    text: str
    actions: tuple[str, ...]
    start: str = "fresh"
    primary_index: int = 0
    filename: str | None = None
    cursor_byte: int | None = None
    lsp: bool = False
    delimiter_bytes: tuple[int, int, int, int] | None = None
    history: bool = False
    origin: str | None = None
    site: str | None = None
    logical_lines: bool = False
    edit_pattern: str | None = None
    control_actions: tuple[str, ...] | None = None
    syntax_history: bool = False

    def endpoint(self):
        if self.delimiter_bytes:
            return "opening" if self.cursor_byte == self.delimiter_bytes[0] else "closing"


def can_type_start(text):
    return len(text) >= 2 and text[0] in ascii_letters


def has_two_physical_lines(text):
    return "\n" in text.removesuffix("\n")


def starting_fixture(case):
    if case.start == "fresh":
        return case.text, ""
    if case.start == "typed" and can_type_start(case.text):
        return case.text[1:], "i" + case.text[0] + "<esc>gg"
    if case.start == "multi" and has_two_physical_lines(case.text):
        # C makes the lower cursor primary. Rotate once to use the upper one.
        return case.text, "C" if case.primary_index == 1 else "C)"
    return None


def generate_text(rng, starts):
    lines = []
    for _ in range(rng.randint(1, 5)):
        fragments = rng.choices(FRAGMENTS, k=rng.randint(0, 4))
        line = rng.choice(("", "", " ", "\t")) + rng.choice(SEPARATORS).join(fragments)
        lines.append(line + rng.choice(("", "", " ", "...")))
    text = "\n".join(lines) + rng.choice(("", "\n"))
    if "typed" in starts and not can_type_start(text):
        text = "a " + text
    if "multi" in starts and not has_two_physical_lines(text):
        if text.endswith("\n"):
            text += "b\n"
        else:
            text += "\nb"
    return text


def source_cursor(rng, text):
    positions = [index for index, char in enumerate(text) if char.isalnum()]
    return len(text[:rng.choice(positions)].encode("utf-8")) if positions else None


def generate_brackets(rng, case, index, fresh):
    delimiters = list(BRACKET_PATTERN.finditer(case.text))
    preferred = [match for match in delimiters if (match[0] in SYMMETRIC) == bool(index % 2)]
    if delimiters:
        target = rng.choice(preferred or delimiters)
        pair = PAIR_KEYS[target[0]]
        offset = target.start()
        nearby = [
            neighbor for neighbor in (offset - 1, offset + 1)
            if 0 <= neighbor < len(case.text) and case.text[neighbor].isalnum()
        ]
        if nearby and index % 4 >= 2:
            offset = rng.choice(nearby)
        cursor = len(case.text[:offset].encode("utf-8"))
    else:
        cursor = source_cursor(rng, case.text)
        pair = "("
    motions = MOTIONS["brackets"]
    first = motions[index % len(motions)]
    actions = ["v"] if rng.randrange(5) == 0 else []
    # Keep edits last so a changed or invalid parse cannot affect later keys.
    followups = () if first in ("mdm", "mrm") else rng.choices(motions[:5], k=rng.randrange(3))
    for key in (first, *followups):
        count = rng.choice(("", "", "", "2", "3")) if key != "mm" else ""
        if key in ("mi", "ma"):
            key += pair if rng.randrange(4) else rng.choice(PAIRS)[1]
        if key == "mrm":
            # If no pair was found, the trailing key should be harmless in normal mode.
            key += rng.choice(("[", "{", '"', "'"))
        actions.append(count + key)
    return replace(case, actions=tuple(actions), cursor_byte=cursor if fresh else None)


def endpoint_cases(case, bounds, index):
    open_start, open_end, close_start, _ = bounds
    opening = case.text.encode("utf-8")[open_start:open_end].decode("utf-8")
    key = MOTIONS["brackets"][index % len(MOTIONS["brackets"])]
    if key in ("mi", "ma"):
        key += PAIR_KEYS[opening[-1]]
    if key == "mrm":
        key += "{" if opening == "[" else "["
    for cursor in (open_start, close_start):
        yield replace(case, actions=(key,), cursor_byte=cursor,
                      delimiter_bytes=bounds)


def generate_endpoints(case, language, index):
    examples = DELIMITED_EXAMPLES[language]
    opening, content, closing = examples[index % len(examples)]
    start = case.text.index(opening + content + closing)
    open_start = len(case.text[:start].encode("utf-8"))
    open_end = open_start + len(opening.encode("utf-8"))
    close_start = open_end + len(content.encode("utf-8"))
    return endpoint_cases(case, (open_start, open_end, close_start, close_start + len(closing.encode("utf-8"))), index)


def generate(rng, family, case, index):
    actions = []
    if family == "find" and case.cursor_byte is not None:
        data = case.text.encode("utf-8")
        before = data[:case.cursor_byte].decode("utf-8").rsplit("\n", 1)[-1]
        after = data[case.cursor_byte:].decode("utf-8").split("\n", 1)[0][1:]
    else:
        before = after = case.text
    for step in range(rng.randint(1, 5)):
        if rng.randrange(4) == 0:
            actions.append(rng.choice(SELECTION_ACTIONS))
        key = rng.choice(MOTIONS[family])
        count = rng.choice(("", "", "", "2", "3", "9", "99"))
        if family == "treesitter":
            if step == 0:
                key = MOTIONS[family][index % len(MOTIONS[family])]
            count = rng.choice(("", "", "", "2", "3"))
        if family == "find":
            if case.filename:
                side = before if key.isupper() else after
                present = tuple(dict.fromkeys(char for char in side if char.isalnum() or char in "_.,)]}"))
            else:
                present = tuple(char for char in "ab_é∀.!" if char in case.text)
            key += rng.choice(present + ("z", "<ret>"))
        actions.append(count + key)
    if rng.randrange(6) == 0:
        actions.append("d")
    return replace(case, actions=tuple(actions))


def motion_cases(rng, family, case, index, starts):
    if family == "macros":
        case = macro_case(rng, case, index)
    elif family == "syntax-history":
        setups = ((), ("<A-;>",), ("v",), ("v", "<A-;>"))
        depth = rng.randint(2, 5)
        actions = setups[index % len(setups)] + ("<A-o>",) * depth + ("<A-i>",) * depth
        case = replace(case, actions=actions, syntax_history=True)
    elif family == "history":
        selection_keys = (("v", "l"), ("w",), ("C",))[index % 3]
        case = replace(case, actions=selection_keys + HISTORY_TAIL, history=True)
    elif family == "brackets":
        case = generate_brackets(rng, replace(case, site=None), index, "fresh" in starts)
    else:
        case = generate(rng, family, case, index)
    for start in starts:
        primary = rng.randrange(2) if start == "multi" else 0
        cursor = case.cursor_byte if start == "fresh" else None
        site = case.site if start == "fresh" else None
        yield replace(case, start=start, primary_index=primary, cursor_byte=cursor, site=site)


def macro_fixture(rng):
    rows = []
    for label in ("one", "two", "three", "four", "five"):
        sample = rng.choice(("éclair", "é", "👩‍💻", "∀", "パー"))
        words = rng.sample(("alpha", "beta", "item", "long_name", "fox"), 3)
        rows.append(f"{label} {sample} [{words[0]}] [{words[1]}] tag {words[2]} tag")
    return "\n".join(rows) + rng.choice(("", "\n"))


def macro_case(rng, case, index):
    query = (source_edit_pattern(rng, case.text) if case.filename else None) or "tag"
    programs = (
        ("w", "<A-;>"), ("v", "2l", "d"), ("f]", "mim"), ("f]", "r界"),
        ("i界x<backspace>é<esc>", "w"), (f"/{query}<ret>", "n"),
        (f"?{query}<ret>", "N"), (f"/{query}<esc>", "l"),
        ("<A-o>", "<A-i>", "l"), ("x", "C", "d"),
        ("%", f"s{query}<ret>", "<A-;>", "r界"),
    )
    round_index, program_index = divmod(index, len(programs))
    body = programs[program_index]
    variant = (program_index + round_index) % 3
    register = ("", '"a', '"A')[variant]
    record_setup, inline_setup = (), ()
    recorded, inline = body, body
    if variant == 2:
        inner = ("w", "l")
        record_setup = ('"zQ', *inner, "Q", "gg")
        inline_setup = (*inner, "gg")
        recorded = ('"zq', *body)
        inline = (*inner, *body)

    relocate = (rng.choice(("2gg", "3gg", "ge")),)
    if index % 4 == 0 and has_two_physical_lines(case.text):
        relocate = ("gg", "C", ")")
    repeat = rng.randint(1, 3)
    count = str(repeat) if repeat > 1 else ""
    actions = (*record_setup, register + "Q", *recorded, "Q", *relocate, register + count + "q")
    control = (*inline_setup, *inline, *relocate, *(inline * repeat))
    return replace(case, actions=actions, control_actions=control)


def edit_fixture(rng, index):
    layout = index // (len(EDIT_REPLACEMENTS) + len(EDIT_ROTATIONS))
    eol = "\r\n" if layout % 4 >= 2 else "\n"
    counts = [rng.randint(1, 3) for _ in range(rng.randint(2, 4))]
    targets = iter(rng.sample(range(10000), sum(counts)))
    lines = []
    for count in counts:
        prefix = rng.choice(("", "\t", "é ", "👩‍💻 ", "∀ "))
        lines.append(prefix + " | ".join(f"AX{next(targets)}" for _ in range(count)))
    return eol.join(lines) + (eol if layout % 2 == 0 else "")


def source_edit_pattern(rng, text):
    words = Counter(re.findall(r"[A-Za-z_][A-Za-z_0-9]*", text))
    candidates = [word for word, count in words.items() if 2 <= count <= 12 and len(word) > 1]
    rng.shuffle(candidates)
    folded = text.lower()
    for word in candidates:
        if words[word] == text.count(word) == folded.count(word.lower()):
            return word
    return None


def edit_case(case, index, pattern):
    if pattern is None:
        raise ValueError(f"No repeated edit target in {case.filename}")
    operations = tuple(EDIT_REPLACEMENTS) if case.filename else (*EDIT_REPLACEMENTS, *EDIT_ROTATIONS)
    operation = operations[index % len(operations)]
    setup = EDIT_SELECTION_VARIANTS[index % len(EDIT_SELECTION_VARIANTS)]
    actions = ("%", f"s{pattern}<ret>", *setup, operation, *UNDO_ROUNDTRIP)
    return replace(case, actions=actions, edit_pattern=pattern)


def generate_cases(rng, families, starts, options):
    files = [(path.name, path.read_bytes().decode("utf-8")) for path in options.file or ()]
    file_count = len(files or options.language or ()) or 1
    for index in range(options.cases):
        iteration, file_index = divmod(index, file_count)
        family = families[(iteration + file_index) % len(families)]
        family_index = iteration // len(families)
        if files:
            filename, text = files[file_index]
        elif options.language:
            language = options.language[file_index]
            filename, text = synthesize(rng, language)
            if family == "syntax-history" and iteration % 2:
                text = omit_closer(rng, text)
        elif family == "edits":
            filename, text = None, edit_fixture(rng, index)
        elif family == "macros":
            filename, text = None, macro_fixture(rng)
        elif family == "brackets":
            filename, text = None, "a({ [b] (c) }) '[(]' \"(x)\" $a + b$\nd(e[f{g}])\n"
        else:
            filename, text = None, generate_text(rng, starts)
        case = Case(text, (), filename=filename, lsp=options.lsp, logical_lines=options.logical_lines)
        if family == "endpoints":
            generated = generate_endpoints(case, language, family_index)
        elif family == "edits":
            pattern = source_edit_pattern(rng, text) if filename else EDIT_TARGET
            generated = (edit_case(case, index, pattern),)
        else:
            if filename and family != "brackets" and "fresh" in starts:
                case = replace(case, cursor_byte=source_cursor(rng, text))
            generated = motion_cases(rng, family, case, family_index, starts)
        yield from ((family, sample) for sample in generated)


def generate_corpus_cases(rng, families, starts, options):
    groups = tracked_sources(options.corpus, options.language, options.lsp)
    for paths in groups.values():
        rng.shuffle(paths)
    languages = tuple(groups)
    inspected = {}
    visits = {}
    for index in range(options.cases):
        iteration, language_index = divmod(index, len(languages))
        language = languages[language_index]
        family = families[(iteration + language_index) % len(families)]
        family_index = iteration // len(families)
        paths = groups[language]
        while paths:
            path = paths.pop()
            if path not in inspected:
                data = path.read_bytes()
                try:
                    text = data.decode("utf-8")
                except UnicodeDecodeError:
                    continue
                if not text.strip() or "\0" in text:
                    continue
                if "typed" in starts and not can_type_start(text):
                    continue
                if "multi" in starts and not has_two_physical_lines(text):
                    continue
                if family == "edits":
                    pattern = source_edit_pattern(rng, text)
                    if pattern is None:
                        continue
                    sites, pairs = {}, {}
                else:
                    pattern = None
                    sites, pairs = syntax_landmarks(path, data, options.nvim, snapshot, edges=family == "syntax-history")
                    if not (pairs if family == "endpoints" else sites):
                        continue
                inspected[path] = (text, sites, pairs, pattern)
            text, sites, pairs, pattern = inspected[path]
            paths.insert(0, path)
            break
        else:
            raise ValueError(f"No suitable {language} corpus files for {family} with --start {options.start}")

        case = Case(text, (), filename=path.name, lsp=options.lsp, origin=str(path),
                    logical_lines=options.logical_lines)
        if family == "endpoints":
            bounds, kind = select_site(rng, pairs, visits)
            generated = endpoint_cases(replace(case, site=kind), bounds, family_index)
        elif family == "edits":
            generated = (edit_case(case, index, pattern),)
        else:
            cursor, kind = select_site(rng, sites, visits)
            if "fresh" in starts:
                case = replace(case, cursor_byte=cursor, site=kind)
            generated = motion_cases(rng, family, case, family_index, starts)
        yield from ((family, sample) for sample in generated)


def executable(path):
    found = shutil.which(str(Path(path).expanduser()))
    if not found:
        raise ValueError(f"Executable unavailable: {path}")
    return str(Path(found).resolve())


def snapshot(command, directory):
    run = subprocess.run(command, cwd=directory, capture_output=True, encoding="utf-8", timeout=30)
    if run.returncode:
        raise ValueError(f"{command[0]} exited with {run.returncode}\n{run.stderr}{run.stdout}")
    try:
        return json.loads(run.stdout)
    except json.JSONDecodeError as error:
        raise ValueError(f"{command[0]} returned invalid snapshot JSON\n{run.stdout}{run.stderr}") from error


def endpoint_failure(case, state):
    if not case.delimiter_bytes or len(case.actions) != 1:
        return None

    key = case.actions[0]
    open_start, open_end, close_start, close_end = case.delimiter_bytes
    ranges = state["ranges"]
    if key == "mm":
        target = close_start if case.endpoint() == "opening" else open_start
        if len(ranges) != 1 or ranges[0]["cursor"] != target:
            return f"should jump to byte {target}"
    elif key.startswith(("mi", "ma")):
        start, end = (open_end, close_start) if key.startswith("mi") else (open_start, close_end)
        if len(ranges) != 1 or sorted((ranges[0]["anchor"], ranges[0]["head"])) != [start, end]:
            return f"should select [{start}, {end})"
    elif key == "mdm" or key.startswith("mrm"):
        left, right = PAIRS_BY_KEY[key[3:]] if key.startswith("mrm") else ("", "")
        data = case.text.encode("utf-8")
        expected = data[:open_start] + left.encode() + data[open_end:close_start] + right.encode() + data[close_end:]
        if state["text"].encode("utf-8") != expected:
            return "should edit exactly the two delimiter tokens"
    return None


def state_differences(left, right):
    fields = [field for field in ("text", "mode", "primary_index") if left[field] != right[field]]
    left_ranges, right_ranges = left["ranges"], right["ranges"]
    if len(left_ranges) != len(right_ranges):
        fields.append("range count")
    else:
        for field in ("anchor", "head", "cursor"):
            if any(a[field] != b[field] for a, b in zip(left_ranges, right_ranges)):
                fields.append(field)
    return fields


def differences(case, helix, neovim):
    fields = state_differences(helix, neovim)
    edits = any(
        action in EDIT_REPLACEMENTS or action.lstrip("0123456789") in EDIT_ROTATIONS
        or action.lstrip("0123456789").startswith(("mdm", "mrm"))
        for action in case.actions
    )
    for name, state in (("Helix", helix), ("Neovim", neovim)):
        if not edits and state["text"] != case.text:
            fields.append(f"{name} changed text during a motion")
        failure = endpoint_failure(case, state)
        if failure:
            fields.append(f"{name} {failure}")
    return tuple(fields)


def nvim_notation(keys):
    return keys.replace("<ret>", "<CR>").replace("<A-", "<M-")


def run_editors(case, options, directory):
    text, setup = starting_fixture(case)
    workspace = directory / "workspace"
    workspace.mkdir(exist_ok=True)
    fixture = workspace / (case.filename or "fixture.txt")
    fixture.write_bytes(text.encode("utf-8"))
    project_marker = PROJECT_MARKERS.get(fixture.suffix) if case.lsp else None
    if case.lsp and fixture.suffix == ".rs":
        project_marker = (
            "Cargo.toml",
            '[package]\nname = "replay_fixture"\nversion = "0.1.0"\nedition = "2021"\n'
            f'[lib]\npath = {json.dumps(fixture.name, ensure_ascii=False)}\n',
        )
    if project_marker:
        marker, contents = project_marker
        if marker != fixture.name:
            (workspace / marker).write_text(contents, encoding="utf-8")
    keys = "".join(case.actions)
    helix_options = []
    if case.cursor_byte is not None:
        helix_options.extend(("--at-byte", str(case.cursor_byte)))
    if case.lsp:
        helix_options.append("--wait-lsp")
    helix = snapshot(
        [
            options.helix,
            "--config", options.helix_config,
            "--log", str(directory / "helix.log"),
            *helix_options,
            "--keys", setup + keys,
            str(fixture),
        ],
        workspace,
    )
    neovim = snapshot(
        [
            options.nvim, "--headless", "-n", "-i", "NONE",
            str(fixture), "-l", str(Path(__file__).with_name("snapshot.lua").resolve()),
            nvim_notation(setup), nvim_notation(keys), case.start,
            "" if case.cursor_byte is None else str(case.cursor_byte),
            "lsp" if case.lsp else "",
            "source" if case.filename else "",
            "logical-lines" if case.logical_lines else "",
        ],
        workspace,
    )
    for name, state in (("Helix", helix), ("Neovim", neovim)):
        if case.filename and not state.get("parser"):
            raise ValueError(f"{name} loaded no Tree-sitter parser for {case.filename}")
        if case.lsp and not state.get("lsp"):
            raise ValueError(f"{name} initialized no language server for {case.filename}")
    return helix, neovim


def compare(case, options, directory, setup_cache):
    if case.syntax_history:
        return compare_syntax_history(case, options, directory)

    if case.control_actions is not None:
        actual = run_editors(case, options, directory)
        control = run_editors(replace(case, actions=case.control_actions), options, directory)
        failures = []
        for name, state, expected in zip(("Helix", "Neovim"), actual, control):
            mismatch = state_differences(state, expected)
            if mismatch:
                failures.append(f"{name} differs from its inline sequence ({', '.join(mismatch)})")
                state["inline"] = expected
        return tuple(failures), *actual

    if case.edit_pattern is not None:
        return compare_edits(case, options, directory)

    if case.start != "fresh" or case.cursor_byte is not None or case.filename:
        # Verify the shared starting selection before judging the tested keys.
        setup = replace(case, actions=())
        if setup not in setup_cache:
            setup_cache[setup] = run_editors(setup, options, directory)
        helix, neovim = setup_cache[setup]
        mismatch = differences(setup, helix, neovim)
        if mismatch:
            return tuple(f"setup {field}" for field in mismatch), helix, neovim
        if case.cursor_byte is not None and helix["ranges"][0]["cursor"] != case.cursor_byte:
            raise ValueError("Starting cursor did not land on the requested byte")
        if case.start == "multi" and (
            len(helix["ranges"]) != 2 or helix["primary_index"] != case.primary_index
        ):
            raise ValueError("Multi-cursor setup did not create two ranges with the requested primary")
        if not case.actions:
            return (), helix, neovim

    if case.history:
        return compare_history(case, options, directory)

    helix, neovim = run_editors(case, options, directory)
    return differences(case, helix, neovim), helix, neovim


def compare_syntax_history(case, options, directory):
    depth = case.actions.count("<A-o>")
    setup_end = len(case.actions) - 2 * depth
    current = run_editors(replace(case, actions=case.actions[:setup_end]), options, directory)
    names = ("Helix", "Neovim")
    histories = [[state] for state in current]

    def bounds(state):
        return [sorted((entry["anchor"], entry["head"])) for entry in state["ranges"]]

    def backward(state):
        return [entry["head"] < entry["anchor"] for entry in state["ranges"]]

    for step in range(1, depth + 1):
        current = run_editors(replace(case, actions=case.actions[:setup_end + step]), options, directory)
        failures = []
        for name, state, history in zip(names, current, histories):
            previous = history[-1]
            old_bounds, new_bounds = bounds(previous), bounds(state)
            if state["text"] != previous["text"] or state["mode"] != previous["mode"]:
                failures.append(f"{name} expansion {step} changed text or mode")
            if any(not any(a <= start <= end <= b for a, b in new_bounds) for start, end in old_bounds):
                failures.append(f"{name} expansion {step} lost part of the previous selection")
            if len(old_bounds) == len(new_bounds) and backward(previous) != backward(state):
                failures.append(f"{name} expansion {step} changed selection direction")
            if state_differences(previous, state):
                history.append(state)
        if failures:
            return tuple(failures), *current

    # Each editor can reach the root at a different depth. Verify exactly the
    # history it accumulated while still replaying all requested expansions.
    for step in range(1, max(map(len, histories))):
        current = run_editors(replace(case, actions=case.actions[:setup_end + depth + step]), options, directory)
        failures = []
        for name, state, history in zip(names, current, histories):
            if step < len(history):
                expected = history[-1 - step]
                changed = state_differences(expected, state)
                if changed:
                    failures.append(f"{name} shrink {step} failed to restore the previous selection ({', '.join(changed)})")
                    state["expected"] = expected
        if failures:
            return tuple(failures), *current
    for state, history in zip(current, histories):
        state["syntax_steps"] = len(history) - 1
    return (), *current


def compare_history(case, options, directory):
    through_delete = len(case.actions) - len(HISTORY_TAIL) + 1
    deleted = run_editors(replace(case, actions=case.actions[:through_delete]), options, directory)
    for name, state in zip(("Helix", "Neovim"), deleted):
        if state["text"] == case.text:
            return (f"after deletion: {name} should have changed the text",), *deleted

    for index, checkpoint in enumerate(("first undo", "redo", "second undo"), 1):
        current = run_editors(replace(case, actions=case.actions[:through_delete + index]), options, directory)
        expected = tuple(state["text"] for state in deleted) if index == 2 else (case.text, case.text)
        failures = tuple(
            f"after {checkpoint}: {name} should restore {'the deletion' if index == 2 else 'the original text'}"
            for name, state, text in zip(("Helix", "Neovim"), current, expected)
            if state["text"] != text
        )
        if failures:
            return failures, *current

    if deleted[0]["text"] != deleted[1]["text"]:
        return ("after deletion: text differs. Both undo checkpoints restored the original.",), *deleted
    return (), *current


def compare_edits(case, options, directory):
    edit_index = len(case.actions) - len(UNDO_ROUNDTRIP) - 1
    setup = case.actions[:edit_index]
    selected = run_editors(replace(case, actions=setup), options, directory)
    backward = "<A-;>" in setup
    expected_ranges = []
    matches = list(re.finditer(case.edit_pattern, case.text))
    for match in matches:
        start, end = (len(case.text[:index].encode("utf-8")) for index in match.span())
        expected_ranges.append((end, start, start) if backward else (start, end, end - 1))
    primary = int(")" in setup)
    failures = []
    for name, state in zip(("Helix", "Neovim"), selected):
        ranges = [(entry["anchor"], entry["head"], entry["cursor"]) for entry in state["ranges"]]
        if ranges != expected_ranges or state["primary_index"] != primary or state["mode"] != "normal":
            failures.append(f"after selection: {name} should select {len(expected_ranges)} matches with primary {primary + 1}")
        if state["text"] != case.text:
            failures.append(f"after selection: {name} changed text during setup")
    if failures:
        return tuple(failures), *selected

    operation = case.actions[edit_index]
    if operation in EDIT_ROTATIONS:
        contents = [match[0] for match in matches]
        shift = -1 if operation == "<A-)>" else 1
        replacements = iter(contents[shift:] + contents[:shift])
        edited = re.sub(case.edit_pattern, lambda _: next(replacements), case.text)
    else:
        edited = re.sub(case.edit_pattern, EDIT_REPLACEMENTS[operation], case.text)
    checkpoints = (("edit", edited), ("first undo", case.text), ("redo", edited), ("second undo", case.text))
    helix_suffix = ""
    if operation == "a界<esc>" and matches[-1].end() == len(case.text):
        # Helix's append_mode can add a line ending to make space at EOF.
        line_ending = re.search(r"\r?\n", case.text)
        helix_suffix = line_ending[0] if line_ending else "\n"
    for end, (checkpoint, expected) in enumerate(checkpoints, edit_index + 1):
        current = run_editors(replace(case, actions=case.actions[:end]), options, directory)
        if checkpoint == "edit" and current[0]["text"] == edited:
            helix_suffix = ""
        helix_expected = expected + helix_suffix if checkpoint in ("edit", "redo") else expected
        failures = tuple(
            f"after {checkpoint}: {name} text differs from the expected bytes"
            for name, state, text in zip(("Helix", "Neovim"), current, (helix_expected, expected))
            if state["text"] != text
        )
        if failures:
            return failures, *current
    return (), *current


def prune(parts, accepts):
    """Remove chunks, then individual elements, while the failure survives."""
    granularity = 2
    while parts:
        size = (len(parts) + granularity - 1) // granularity
        for start in range(0, len(parts), size):
            shorter = parts[:start] + parts[start + size:]
            if accepts(shorter):
                parts = shorter
                granularity = max(2, granularity - 1)
                break
        else:
            if size == 1:
                break
            granularity = min(len(parts), granularity * 2)
    return parts


def shrink_counts(case, fails):
    for index, action in enumerate(case.actions):
        key = action.lstrip("0123456789")
        if key == action:
            continue
        original_count = int(action[:-len(key)])
        for count in range(1, min(original_count, 4)):
            simpler = key if count == 1 else str(count) + key
            actions = case.actions[:index] + (simpler,) + case.actions[index + 1:]
            candidate = replace(case, actions=actions)
            if fails(candidate):
                case = candidate
                break
    return case


def minimize(case, fails):
    case = replace(case, actions=prune(case.actions, lambda actions: fails(replace(case, actions=actions))))
    case = shrink_counts(case, fails)
    if case.filename or case.cursor_byte is not None:
        return case
    lines = tuple(case.text.splitlines(keepends=True))
    lines = prune(lines, lambda parts: fails(replace(case, text="".join(parts))))
    case = replace(case, text="".join(lines))
    case = replace(case, text=prune(case.text, lambda text: fails(replace(case, text=text))))
    case = replace(case, actions=prune(case.actions, lambda actions: fails(replace(case, actions=actions))))
    return shrink_counts(case, fails)


def validate_case(case):
    if starting_fixture(case) is None or case.primary_index not in (0, 1):
        raise ValueError("Replay fixture cannot produce the requested starting state")
    if case.filename is not None and (
        not isinstance(case.filename, str)
        or case.filename in ("", ".", "..")
        or Path(case.filename).name != case.filename
    ):
        raise ValueError("Replay filename must be a single filename")
    if case.lsp and not case.filename:
        raise ValueError("--lsp requires a source filename")
    if type(case.history) is not bool or (
        case.history and (not case.filename or case.delimiter_bytes or case.actions[-4:] != HISTORY_TAIL)
    ):
        raise ValueError("History replays need a source filename and must end in d, u, U, u")
    if case.edit_pattern is not None:
        pattern = case.edit_pattern
        if not isinstance(pattern, str) or not (pattern == EDIT_TARGET or re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", pattern)):
            raise ValueError("Edit replays require a literal source word or the generated edit pattern")
        if (
            case.start != "fresh" or case.cursor_byte is not None or case.history or case.delimiter_bytes
            or len(case.actions) < 6 or case.actions[:2] != ("%", f"s{pattern}<ret>")
            or case.actions[2:-4] not in EDIT_SELECTION_VARIANTS
            or case.actions[-4] not in (*EDIT_REPLACEMENTS, *EDIT_ROTATIONS) or case.actions[-3:] != UNDO_ROUNDTRIP
            or len(re.findall(pattern, case.text)) < 2
        ):
            raise ValueError("Edit replays require a fresh start, multiple matches, an edit, and u, U, u")
    if case.control_actions is not None and (case.history or case.edit_pattern or case.delimiter_bytes):
        raise ValueError("An inline control cannot be combined with another replay check")
    if type(case.syntax_history) is not bool:
        raise ValueError("Replay syntax_history must be a boolean")
    if case.syntax_history:
        depth = case.actions.count("<A-o>")
        tail = ("<A-o>",) * depth + ("<A-i>",) * depth
        if (not case.filename or not depth or case.actions[-len(tail):] != tail
            or case.history or case.edit_pattern or case.delimiter_bytes or case.control_actions is not None):
            raise ValueError("Syntax history requires a source file and matching expand and shrink sequences")
    if type(case.logical_lines) is not bool:
        raise ValueError("Replay logical_lines must be a boolean")
    if any(value is not None and not isinstance(value, str) for value in (case.origin, case.site)):
        raise ValueError("Replay origin and site must be strings")
    if case.cursor_byte is not None:
        data = case.text.encode("utf-8")
        if (
            case.start != "fresh"
            or type(case.cursor_byte) is not int
            or not 0 <= case.cursor_byte < len(data)
            or data[case.cursor_byte] in (10, 13)
            or data[case.cursor_byte] & 0xC0 == 0x80
        ):
            raise ValueError("Replay cursor_byte must point to a UTF-8 character on a physical line with a fresh start")
    if case.delimiter_bytes is not None:
        open_start, open_end, close_start, close_end = case.delimiter_bytes
        data = case.text.encode("utf-8")
        if (
            not 0 <= open_start < open_end < close_start < close_end <= len(data)
            or case.cursor_byte not in (open_start, close_start)
            or any(offset < len(data) and data[offset] & 0xC0 == 0x80 for offset in case.delimiter_bytes)
        ):
            raise ValueError("Replay delimiter_bytes must describe two UTF-8 tokens around nonempty content")
        if len(case.actions) != 1 or case.actions[0] not in ENDPOINT_COMMANDS:
            raise ValueError("Endpoint replays require one complete match command")


def report_context(helix, neovim):
    return " | ".join(
        f"{name} parser {state['parser']}, LSP {', '.join(state['lsp']) or 'unattached'}"
        for name, state in (("Helix", helix), ("Neovim", neovim))
    )


def describe_cursor(case):
    if case.cursor_byte is None:
        return
    before = case.text.encode("utf-8")[:case.cursor_byte].decode("utf-8")
    row = before.count("\n") + 1
    column = len(before.rsplit("\n", 1)[-1]) + 1
    side = f", {case.endpoint()} delimiter" if case.endpoint() else ""
    print(f"Cursor at {case.filename or 'fixture.txt'}:{row}:{column} (byte {case.cursor_byte}{side})")


def report_failure(case, mismatch, helix, neovim, options):
    if case.origin:
        print("Source:", case.origin)
    if case.site:
        print("Syntax:", case.site)
    describe_cursor(case)
    print("Differences:", ", ".join(mismatch))

    payload = asdict(case)
    if options.save_replays:
        payload.update(differences=mismatch, helix=helix, neovim=neovim)
        with tempfile.NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=options.save_replays,
            prefix="replay-", suffix=".json", delete=False,
        ) as replay:
            json.dump(payload, replay, ensure_ascii=False, indent=2)
            replay.write("\n")
        print("Replay file:", replay.name, flush=True)
    else:
        print("Replay:", json.dumps(payload, ensure_ascii=False))
        print("Helix:", json.dumps(helix, ensure_ascii=False))
        print("Neovim:", json.dumps(neovim, ensure_ascii=False), flush=True)


def check_logical_layout(config):
    import tomllib

    with Path(config).open("rb") as handle:
        settings = tomllib.load(handle)
    if settings.get("editor", {}).get("soft-wrap", {}).get("enable", False):
        raise ValueError("--logical-lines requires Helix soft wrapping to be disabled")
    print("Layout: logical lines (wrapping disabled)", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helix", default="~/Projects/helix/target/debug/hx")
    parser.add_argument("--helix-config", type=Path, required=True)
    parser.add_argument("--nvim", default="nvim")
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--cases", type=int, default=32)
    parser.add_argument("--family", choices=(*MOTIONS, "endpoints", "history", "edits", "macros", "syntax-history"))
    parser.add_argument("--start", choices=(*STARTS, "all"), default="fresh")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--file", action="append", type=Path, help="sample a UTF-8 source file, repeatable")
    source.add_argument("--corpus", action="append", type=Path, help="sample tracked source files under a Git directory, repeatable")
    parser.add_argument("--language", action="append", choices=sorted(set(LANGUAGES.values())),
                        help="generate fixtures or filter corpus languages, repeatable")
    parser.add_argument("--lsp", action="store_true", help="require an initialized language server in both editors")
    parser.add_argument("--logical-lines", action="store_true", help="compare with wrapping disabled in both editors")
    parser.add_argument("--keep-going", action="store_true", help="continue after reporting each mismatch")
    parser.add_argument("--replay", type=Path, help="JSON object with text and actions from a previous failure")
    parser.add_argument("--save-replays", type=Path, help="write full failure replays to this directory")
    options = parser.parse_args()
    if options.cases < 1:
        parser.error("--cases must be positive")
    has_source = options.language or options.file or options.corpus
    if has_source and options.replay:
        parser.error("--file, --language, and --corpus cannot be combined with --replay")
    if options.file and options.language:
        parser.error("--language filters --corpus or generates fixtures without --file")
    if options.language and not options.corpus and any(language not in SOURCES for language in options.language):
        parser.error("This language requires --corpus")
    if options.family in ("treesitter", "history", "syntax-history") and not (has_source or options.replay):
        parser.error(f"--family {options.family} requires a source file")
    if options.family == "endpoints" and not options.replay and (
        not (options.language or options.corpus) or options.start != "fresh"
    ):
        parser.error("--family endpoints requires --language or --corpus and a fresh start")
    if options.family == "edits" and not options.replay and options.start != "fresh":
        parser.error("--family edits builds its own multicursor setup from a fresh start")
    if options.lsp and not (has_source or options.replay):
        parser.error("--lsp requires a source file")
    options.helix = executable(options.helix)
    options.nvim = executable(options.nvim)
    options.helix_config = str(options.helix_config.expanduser().resolve(strict=True))

    rng = random.Random(options.seed)
    if options.family:
        families = (options.family,)
    else:
        families = tuple(
            family for family in MOTIONS if has_source or family != "treesitter"
        )
    starts = STARTS if options.start == "all" else (options.start,)
    if options.corpus:
        cases = generate_corpus_cases(rng, families, starts, options)
    else:
        cases = generate_cases(rng, families, starts, options)
    if options.replay:
        saved = json.loads(options.replay.read_text(encoding="utf-8"))
        if (
            not isinstance(saved, dict)
            or not isinstance(saved.get("text"), str)
            or not isinstance(saved.get("actions"), list)
            or not all(isinstance(action, str) and action for action in saved["actions"])
        ):
            raise ValueError("Replay JSON requires a text string and an array of key actions")
        delimiters = saved.get("delimiter_bytes")
        if delimiters is not None and (
            not isinstance(delimiters, list) or len(delimiters) != 4 or any(type(byte) is not int for byte in delimiters)
        ):
            raise ValueError("Replay delimiter_bytes must be a list of four byte offsets")
        control = saved.get("control_actions")
        if control is not None and (
            not isinstance(control, list) or not all(isinstance(action, str) and action for action in control)
        ):
            raise ValueError("Replay control_actions must be an array of key actions")
        case = Case(
            text=saved["text"],
            actions=tuple(saved["actions"]),
            start=saved.get("start", "fresh"),
            primary_index=saved.get("primary_index", 0),
            filename=saved.get("filename"),
            cursor_byte=saved.get("cursor_byte"),
            lsp=saved.get("lsp", False) or options.lsp,
            delimiter_bytes=None if delimiters is None else tuple(delimiters),
            history=saved.get("history", False),
            origin=saved.get("origin"),
            site=saved.get("site"),
            logical_lines=saved.get("logical_lines", False) or options.logical_lines,
            edit_pattern=saved.get("edit_pattern"),
            control_actions=tuple(control) if control is not None else None,
            syntax_history=saved.get("syntax_history", False),
        )
        cases = iter((("replay", case),))
        options.logical_lines = case.logical_lines
    if options.logical_lines:
        check_logical_layout(options.helix_config)
    if options.save_replays:
        options.save_replays = options.save_replays.expanduser().resolve()
        options.save_replays.mkdir(parents=True, exist_ok=True)

    failures = 0
    syntax_steps = 0
    contexts = set()
    sources = set()
    syntax_sites = set()
    opening_failed = False
    with tempfile.TemporaryDirectory(prefix="helix-replay-") as path:
        for index, (family, case) in enumerate(cases, 1):
            validate_case(case)
            directory = Path(path) / str(index)
            directory.mkdir()
            # Action-only reductions share the same independently verified setup.
            setup_cache = {}
            mismatch, helix, neovim = compare(case, options, directory, setup_cache)
            if case.origin:
                sources.add(case.origin)
            if case.site:
                syntax_sites.add(case.site)
            endpoint = case.endpoint()
            if endpoint == "opening":
                opening_failed = bool(mismatch)
            if case.filename:
                context = report_context(helix, neovim)
                if context not in contexts:
                    print(context, flush=True)
                    contexts.add(context)
            if not mismatch:
                if case.syntax_history:
                    syntax_steps += helix["syntax_steps"] + neovim["syntax_steps"]
                if endpoint == "closing" and opening_failed:
                    print(f"Case {index}, closing delimiter passed")
                    if not options.keep_going:
                        break
                continue
            failures += 1
            if not options.replay:
                print(f"Seed {options.seed}, case {index}, family {family}, start {case.start}")
                if endpoint == "closing" and not opening_failed:
                    print(f"Case {index - 1}, opening delimiter passed")
            if (not options.replay and case.delimiter_bytes is None and not case.history
                and case.edit_pattern is None and case.control_actions is None and not case.syntax_history):
                if not options.save_replays:
                    print("Generated:", json.dumps(asdict(case), ensure_ascii=False))

                def retains_mismatch(candidate):
                    return starting_fixture(candidate) is not None and compare(
                        candidate, options, directory, setup_cache
                    )[0] == mismatch

                minimal = minimize(case, retains_mismatch)
                replayed, left, right = compare(minimal, options, directory, setup_cache)
                if replayed == mismatch:
                    case, helix, neovim = minimal, left, right
            report_failure(case, mismatch, helix, neovim, options)
            if not options.keep_going and endpoint != "opening":
                break

    if options.corpus:
        print(f"Corpus sampled {len(sources)} files and {len(syntax_sites)} syntax kinds")
        if syntax_sites:
            layers = sorted({site.split(":", 1)[0] for site in syntax_sites})
            print("Sampled syntax layers:", ", ".join(layers))
    if options.family == "syntax-history" or (options.replay and case.syntax_history):
        print(f"Restored {syntax_steps} syntax expansion steps across both editors")
    if failures:
        if case.delimiter_bytes:
            result = "failed endpoint checks"
        elif case.history:
            result = "failed history checks"
        elif case.edit_pattern is not None:
            result = "failed edit checks"
        elif case.control_actions is not None:
            result = "failed inline comparison"
        elif case.syntax_history:
            result = "failed syntax history checks"
        else:
            result = "differed"
        print(f"{failures} of {index} cases {result} (seed {options.seed})")
        return 1

    if options.replay:
        print("Replay matched")
    else:
        print(f"All {index} cases matched (seed {options.seed})")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(error, file=sys.stderr)
        sys.exit(2)
