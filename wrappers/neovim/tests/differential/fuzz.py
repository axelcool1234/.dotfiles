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
REGEX_PATTERNS = (
    "tag[0-9]+", "[a-z]+", "a{2,4}b|tag", "é|∀", "a.*b", "^tag", "tag$",
    r"tag\n", "a+|b+", "^[a-z0-9]+", "[é∀a]+", "a+b$",
)
STARTS = ("fresh", "typed", "multi")
INPUT_BATCH_BREAK = "<replay-flush>"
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
LAYOUT_KEYS = ("&", "J", "<A-J>")
LINE_INSERT_KEYS = ("p", "P", "]<space>", "[<space>")
EDIT_TARGET = "AX[0-9]+"
EDIT_SELECTION_VARIANTS = ((), ("<A-;>",), (")",), ("<A-;>", ")"))
MULTICURSOR_INSERTS = (
    "i界x<backspace>é<esc>", "a界x<backspace>é<esc>", "c界x<backspace>é<esc>",
    "o界x<backspace>é<esc>", "O界x<backspace>é<esc>", "iX<ret>Y<esc>", "oX<ret>Y<esc>",
    "iab<left><backspace>界<esc>", "aX<left>é<esc>", "cax<left><backspace>β<esc>",
)
LINE_COMMENT_KEYS = ("<space>c", "<C-c>", "<space><A-c>")
CASE_KEYS = ("~", "`", "<A-`>")
INTEGER_KEYS = ("<C-a>", "<C-x>")
REPLACE_KEYS = ("r界", "r<tab>", "r<ret>", "r<left>", "R")
COMBINING_REPLACE_KEYS = ("ŕ", "r̈")
JUMPLIST_TARGET = "jump-target.txt"
BUFFER_NAVIGATION_TARGETS = ("second.txt", "third.txt")
FILE_TARGETS = ("notes.txt", "docs/subdir/topic.txt", "édition/東京.txt", "draft,", "space name.txt", "%notes.txt")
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
    multicursor: bool = False
    jumplist: bool = False
    indent_size: int | None = None
    file_target: str | None = None
    git_base: str | None = None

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
    elif family == "regex":
        pattern = REGEX_PATTERNS[index % len(REGEX_PATTERNS)]
        setup = rng.choice((("%",), ("%", "stag[0-9]+|a+b<ret>"), ("l", "x")))
        case = replace(case, actions=(*setup, f"s{pattern}<ret>"))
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


def regex_fixture(rng):
    lines = ["tag0 aab é tag", ""]
    for _ in range(rng.randint(2, 5)):
        token = f"tag{rng.randrange(100)}"
        words = ["a" * rng.randint(1, 5) + "b", token, rng.choice(("é", "∀", "baba", "ab", "tag"))]
        rng.shuffle(words)
        lines.append(rng.choice((" ", "  ", "\t")).join(words))
    return "\n".join(lines) + rng.choice(("", "\n"))


def macro_case(rng, case, index):
    query = (source_edit_pattern(rng, case.text) if case.filename else None) or "tag"
    programs = (
        ("w", "<A-;>"), ("v", "2l", "d"), ("f]", "mim"), ("f]", "r界"),
        ("i界x<backspace>é<esc>", "w"), (f"/{query}<ret>", "n"),
        (f"?{query}<ret>", "N"), (f"/{query}<esc>", "l"),
        ("<A-o>", "<A-i>", "l"), ("x", "C", "d"),
        ("%", f"s{query}<ret>", "<A-;>", "r界"),
        ("rQ",),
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


def multicursor_case(rng, index):
    text = edit_fixture(rng, index)
    eol = "\r\n" if "\r\n" in text else "\n"
    text += "tail" + eol if text.endswith("\n") else eol + "tail"
    round_index, insert_index = divmod(index, len(MULTICURSOR_INSERTS))
    selection = EDIT_SELECTION_VARIANTS[round_index % len(EDIT_SELECTION_VARIANTS)]
    insert = MULTICURSOR_INSERTS[insert_index]
    actions = ("%", f"s{EDIT_TARGET}<ret>", *selection, insert, *UNDO_ROUNDTRIP)
    return Case(text, actions, multicursor=True)


def register_case(rng, index):
    token = rng.choice(("a", "é", "界", "é", "👩‍💻"))
    suffix = rng.choice(("", "\n", "\r\n"))
    first = rng.choice("abcABC$!")
    second = first if index % 2 == 0 else rng.choice("abcABC$!".replace(first, ""))
    paste = "p" if index % 4 < 2 else "P"
    # The first yank queues cleanup. The new prefix must persist across an
    # event-loop turn before the paste arrives, including for the same name.
    actions = ("l", f'"{second}y', "h", f'"{first}y', f'"{second}', INPUT_BATCH_BREAK, paste)
    return Case(f"{token}X tail{suffix}", actions)


def selection_case(rng, index):
    operation = CASE_KEYS[index % len(CASE_KEYS)]
    variant = index // len(CASE_KEYS)
    eol = rng.choice(("\n", "\r\n"))
    tokens = ("aBc", "é", "Σ", "ß", "İ", "é", "Aͅ", "👩‍💻", "🇺🇸", "中", "123")
    pattern = "|".join(tokens)
    rows = [
        " ".join(rng.choices(tokens, k=rng.randint(3, 11)))
        for _ in range(rng.randint(2, 5))
    ]
    text = eol.join(rows) + rng.choice(("", eol))
    setup = (
        ("%",),
        ("%", f"s{pattern}<ret>"),
        ("%", f"s{pattern}<ret>", ")", "<A-;>"),
        ("%", "v"),
        ("%",),
        (),
    )[variant % 6]
    if variant % 6 == 4:
        text = "👩‍💻 123 中" + eol
        setup += ("v",)
    elif variant % 6 == 5:
        text = rng.choice(("Aͅ", "ß", "İ")) + " " + text
    tail = ((), ("u",), ("u", "U"))[variant // 6 % 3]
    return Case(text, (*setup, operation, *tail))


def integer_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    tokens = ("99", "-001", "-000", "+9", "099", "0xff", "0x+A9E", "0o077", "0b0011", "9_999", "skip",
              "9007199254740991", str(rng.randint(-400, 400)))
    rows = [" | ".join(rng.choices(tokens, k=rng.randint(2, 5))) for _ in range(rng.randint(2, 4))]
    pattern = r"[^ \r\n|]+"
    setup = ("%", f"s{pattern}<ret>")
    if scenario == 0:
        rows, setup = ["9 | skip"], ()
    elif scenario == 1:
        rows, setup = ["skip"], ("%", "v")
    elif scenario == 2:
        rows, setup = ["0b000"], ("%", "s0b000<ret>", "v")
    elif scenario in (4, 6):
        setup += (")", "<A-;>")
    if scenario == 6:
        setup += ("v",)

    operation = INTEGER_KEYS[1 if scenario == 2 else (layout + scenario) % 2]
    count = rng.choice(("", "2", "11", "17"))
    prefix = ('"#',) if scenario >= 5 else ()
    tail = ((), ("u",), ("u", "U"))[layout % 3] if scenario >= 3 else ()
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, (*setup, *prefix, count + operation, *tail))


def replace_case(rng, index):
    variant, operation_index = divmod(index, len(REPLACE_KEYS))
    operation = REPLACE_KEYS[operation_index]
    eol = rng.choice(("\n", "\r\n"))
    parts = ("aBc", "café", "é", "👩‍💻", "🇺🇸", "中", "12")
    rows = ["|".join(rng.choices(parts, k=rng.randint(3, 8))) for _ in range(rng.randint(2, 4))]
    text = eol.join(rows) + rng.choice(("", eol))
    scenario = variant % 6
    empty_only = variant // 6 % 2 == 0
    pattern = "|".join(parts)
    setup = (
        ("%",),
        ("%", f"s{pattern}<ret>", ")", "<A-;>"),
        ("%", "v"),
        ("v",),
        ("j", "v", "k"),
        ("C", "(", "<A-,>") if empty_only else ("C",),
    )[scenario]
    if scenario == 5:
        text = "tag" + eol
    if operation == "R":
        text = "PAY1 PAY2" + eol + text
        start = "ge" if scenario == 5 else "gg"
        if scenario == 5:
            # Both editors can replace the last cell. The wrapper also
            # supports R as insertion at explicit zero-width targets.
            setup = ("gl",)
        setup = ("%", "sPAY[0-9]<ret>", '"ay', start, ";", *setup, '"a')
        operation = "2R" if variant % 2 else "R"
    tail = ((), ("u",), ("u", "U"))[variant // 6 % 3]
    if operation == "r<left>" or (scenario == 5 and empty_only):
        tail = ()
    return Case(text, (*setup, operation, *tail))


def adjacent_replace_case(rng, index):
    eol = rng.choice(("\n", "\r\n"))
    mode = index % 3
    fragments = ("a", "b", "é", "中", "X7") if mode == 0 else ("a", "b", "中", "X7")
    rows = []
    for _ in range(rng.randint(2, 5)):
        runs = ["".join(rng.choices(fragments, k=rng.randint(2, 8))) for _ in range(rng.randint(1, 3))]
        rows.append(rng.choice(("", "λ", "👩‍💻 ")) + " ∀ ".join(runs) + rng.choice(("", "界", " 👩‍💻")))
    text = eol.join(rows) + rng.choice(("", eol))
    setup = ("%", "sa|b|é|中|X7<ret>")
    if index % 4 >= 2:
        setup += (")", "<A-;>")
    if mode == 2:
        text = "PAY1 PAY2" + eol + text
        setup = ("%", "sPAY[0-9]<ret>", '"ay', *setup, '"a')
        operation = "R"
    else:
        operation = rng.choice(("r界", *COMBINING_REPLACE_KEYS))
    tail = ((), ("u",), ("u", "U"), ("<A-u>",), ("<A-u>", "<A-U>"))[index // 3 % 5]
    return Case(text, (*setup, operation, *tail))


def multiline_replace_case(rng, index):
    layout, scenario = divmod(index, 6)
    eol = "\r\n" if layout % 2 else "\n"
    operation = "r<ret>"
    setup = ()
    if scenario == 0:
        rows = []
        for _ in range(3):
            runs = ["".join(rng.choices("AB", k=rng.randint(2, 7))) for _ in range(2)]
            rows.append("∀" + " ∀ ".join(runs))
        text = eol.join(rows) + rng.choice(("", eol))
        pattern = "[AB]"
    elif scenario == 1:
        # Four scalars become two CRLF pairs. An interior start can land
        # between CR and LF if the first source cell is a single scalar.
        pair = rng.choice(("A👩‍💻", "👩‍💻A"))
        text = eol.join((pair, "λ " + pair + " ∀", "tail")) + rng.choice(("", eol))
        pattern = "A|👩‍💻"
    elif scenario == 2:
        text = eol.join(("qA", "BqA", "Bqx")) + rng.choice(("", eol))
        pattern = r"A|\r?\n|B"
        operation = rng.choice(("r界", "r<ret>"))
    elif scenario == 3:
        text = eol.join(("prefix AB", "AB")) + eol
        pattern = r"[AB]|\r?\n"
        operation = rng.choice(("r界", "r<ret>"))
    elif scenario == 4:
        text = eol.join(("PX", "PY", "AB ∀ AB", "λAB")) + rng.choice(("", eol))
        setup = ("%", r"sPX\r?\nPY<ret>", '"ay')
        pattern = "[AB]"
        operation = "2R" if layout % 3 == 0 else "R"
    else:
        text = eol.join(("qA", "BCqx", "qA", "BCqx")) + rng.choice(("", eol))
        pattern = r"A\r?\nB|C"
        operation = rng.choice(("r界", "r<ret>"))
    setup += ("%", f"s{pattern}<ret>")
    if layout % 4 >= 2:
        setup += (")", "<A-;>")
    if scenario == 4:
        setup += ('"a',)
    tail = ((), ("u",), ("u", "U"), ("<A-u>", "<A-U>"))[layout // 2 % 4]
    return Case(text, (*setup, operation, *tail))


def comments_case(rng, index):
    indent = rng.choice(("", "  ", "\t"))
    rows = [f"{indent}print('AX{row} {rng.choice(FRAGMENTS)}')" for row in range(rng.randint(2, 6))]
    comment = LINE_COMMENT_KEYS[index % len(LINE_COMMENT_KEYS)]
    tail = ((), (comment,), ("u",), ("u", "U"))[index // len(LINE_COMMENT_KEYS) % 4]
    selection = rng.choice((")", "<A-;>"))
    actions = ("%", f"s{EDIT_TARGET}<ret>", selection, comment, *tail)
    return Case("\n".join(rows) + "\n", actions, filename="fixture.lua")


def injected_comments_case(rng, index):
    layout, scenario = divmod(index, 4)
    eol = "\r\n" if layout % 2 else "\n"
    indent = rng.choice(("", "  "))
    commented = scenario == 3
    lua_prefix = "-- " if commented else ""
    python_prefix = "# " if commented else ""
    lua = [f"{indent}{lua_prefix}print('AX{row} {rng.choice(FRAGMENTS)}')" for row in range(3)]
    python = [f"{indent}{python_prefix}print('PY{row} {rng.choice(FRAGMENTS)}')" for row in range(3)]
    rows = ("Intro", "", "```lua", *lua, "```", "", "Between", "", "```python", *python, "```", "", "Outro")
    pattern = "AX[0-9]+" if layout % 3 != 2 else "PY[0-9]+"
    comment = LINE_COMMENT_KEYS[layout % len(LINE_COMMENT_KEYS)]
    variant = rng.choice(EDIT_SELECTION_VARIANTS) if scenario != 0 else ("v",)
    tail = ((), (comment,), (("u", "U") if layout % 2 else ("u",)), ())[scenario]
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, ("%", f"s{pattern}<ret>", *variant, comment, *tail), filename="fixture.md")


def nul_lines_case(rng, index):
    layout, scenario = divmod(index, 9)
    eol = "\r\n" if layout % 2 else "\n"
    first = rng.choice(("a", "é", "界", "é", "👩‍💻"))
    words = ("ab", "cd") if scenario == 0 and layout % 2 else ("ab", "áb", "界z", "βy")
    rows = [f"{first}\0{rng.choice(words)} tail" for _ in range(rng.randint(2, 4))]
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    tail = ((), ("u",), ("u", "U"))[layout % 3]
    if scenario == 8:
        text = eol.join((rows[0], "".join(rng.choices("ABC", k=rng.randint(3, 6))) + "Z")) + eol
        return Case(text, ("2g|", "y", "j", "gh", "x", "s[ABC]<ret>", "R", *tail))
    motion = ("l",) if layout % 2 == 0 else ("2g|", "w")
    search = ("*", "n", "N") if layout % 2 == 0 else ("*",)
    actions = (
        motion,
        ("2l", "h", "l"),
        ("3g|",),
        ("2g|", "r界", *tail),
        ("2g|", "C", "r界", *tail),
        ("%", CASE_KEYS[layout % len(CASE_KEYS)], *tail),
        ("2g|", *search),
        ("2g|", "C", "2g|"),
    )[scenario]
    return Case(text, actions)


def nul_regex_case(rng, index):
    layout, scenario = divmod(index, 12)
    eol = "\r\n" if layout % 2 else "\n"
    first, second = rng.choice(("a", "α", "界")), rng.choice(("b", "β", "é"))
    third, fourth = rng.choice(("c", "δ", "中")), rng.choice(("d", "λ", "ø"))
    last = rng.choice(("x", "é", "界", "λ"))
    text = eol.join((f"{first}\0{second}, {third}\0{fourth}, {last}", "tail")) + (eol if layout // 2 % 2 else "")
    # Start regex commands in Normal mode with the clipped selection retained.
    line = ("v10l", "<esc>")
    left, right = f"{first}.{second}", f"{third}.{fourth}"
    pair = f"s{left}|{right}<ret>"
    actions = (
        (*line, "s.<ret>"),
        (*line, pair, f"K{right}<ret>"),
        (*line, pair, f"<A-K>{left}<ret>"),
        (*line, "S, <ret>"),
        (*line, r"s\n<ret>"),
        ("lv2l", "<esc>", "s.+<ret>"),
        (*line, f"s^{left}|.$<ret>"),
        (*line, "s[^a-z, ]<ret>"),
        ("%", f"s{left}|{right}|tail<ret>"),
        ("%", f"s{left}|{right}|tail<ret>", f"K{right}<ret>"),
        ("%", "S, <ret>"),
        ("%", "K^tail<ret>"),
    )[scenario]
    return Case(text, actions)


def word_spans_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    unit = rng.choice(("az", "éλ", "日本", "alpha_"))
    word = unit * rng.randint(90, 240)
    if scenario in (3, 4, 5):
        word = f"{word}.!{word}"
    text = eol.join((f"{word} tail end", f"{unit * rng.randint(50, 140)} next"))
    if layout // 2 % 2:
        text += eol
    actions = (("w",), ("e",), ("b",), ("W",), ("E",), ("B",), ("v", "2w"), ("%", "s^.<ret>", "e"))[scenario]
    cursor = len(word.encode("utf-8")) if scenario in (2, 5) else None
    return Case(text, actions, cursor_byte=cursor)


def word_object_case(rng, index):
    layout, scenario = divmod(index, 16)
    eol = "\r\n" if layout % 2 else "\n"
    unit = rng.choice(("az", "éλ", "日本", "alpha_"))
    first = unit * rng.randint(2, 5)
    last = unit * rng.randint(1, 4)
    cursor = 0
    rows = None
    if scenario == 0:
        lead = unit * rng.randint(80, 170)
        line, actions = f"{lead}{first}.!", ("miw",)
        cursor = len(lead.encode())
    elif scenario == 1:
        line, actions = f"{first}\t  {last}", ("maw",)
    elif scenario == 2:
        line, actions = f"{first}[x✝].{last} next", ("maW",)
    elif scenario in (3, 14):
        rows = [f"{first}TAG{number}{last}" for number in range(rng.randint(2, 5))]
        modifier = ("<A-;>", "v") if scenario == 3 else ("v",)
        actions = ("%", "sTAG[0-9]<ret>", ")", *modifier, "miw")
    elif scenario == 4:
        line = ("Ax" + unit) * rng.randint(22, 55)
        actions = ("%", "sA<ret>", "miW")
    elif scenario == 5:
        line, actions = f"x {first}\u1680{last}", ("maw",)
        cursor = 2
    elif scenario == 6:
        gap = rng.choice(("\u200b", "\u180e", "\ufeff"))
        line, actions = f"{first}{gap}{last}", ("miW",)
    elif scenario == 7:
        gap = rng.choice(("\v", "\f", "\u0085", "\u2028", "\u2029"))
        line, actions = f"{first}{gap}{last}", ("miW",)
    elif scenario == 8:
        line, actions = "#\x01\0!", ("miw",)
        cursor = 1
    elif scenario == 9:
        rows, actions = [f"x {first}"], ("99l", rng.choice(("miw", "maw")))
    elif scenario == 10:
        line, actions = f"x\u202f{first}|{last}", ("maw",)
        cursor = len("x\u202f".encode())
    elif scenario == 11:
        line, actions = f"{first}\u00a0\u202f\u3000{last}", ("maw",)
    elif scenario == 12:
        gap = rng.choice(("\u200b", "\u180e", "\ufeff"))
        line, actions = f"{first}{gap}{last}", ("maw",)
    elif scenario == 13:
        line, actions = f"{first}\u00a0{last}", ("miw",)
        cursor = len(first.encode())
    else:
        line, actions = f"{first} \u0301  {last}", ("maw",)
    if rows is None:
        rows = [line, "last row"]
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, actions, cursor_byte=cursor or None)


def horizontal_case(rng, index):
    layout, scenario = divmod(index, 11)
    eol = "\r\n" if layout % 2 else "\n"
    final_newline = layout // 2 % 2 == 0
    fragments = ("a", "界", "é", "👩‍💻", "👍🏽", "🇺🇸", "\t", "\0")
    lengths = (rng.randint(120, 270), 0, rng.randint(8, 31), rng.randint(6, 18))
    rows = ["A" + "".join(rng.choices(fragments, k=length - 1)) if length else "" for length in lengths]
    text = eol.join(rows) + (eol if final_newline else "")
    within = rng.randint(1, lengths[0] - 1)
    across = lengths[0] + 2 + rng.randint(1, lengths[2] - 1)
    beyond = sum(lengths) + len(rows) + 40
    multi = ("%", "s^A<ret>")
    actions = (
        (f"{within}l",),
        (f"{across}l",),
        ("v", f"{across}l"),
        (f"{across}l", "v", f"{across - within}h"),
        (f"{within + 2}h",),
        (f"{beyond}l",),
        ("v", f"{beyond}l"),
        (*multi, "5l"),
        (*multi, ")", "v", "5l"),
        (f"{beyond}h",),
        (f"{beyond}l", "h"),
    )[scenario]
    cursor = len((eol.join(rows[:2]) + eol).encode("utf-8")) if scenario in (4, 9) else None
    return Case(text, actions, cursor_byte=cursor)


def display_columns_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    blocks = ("abcd", "界éa", "\t", " é界", "éaαβ")
    widths = rng.randint(45, 100)
    # The editors can size emoji differently. Keep the emoji prefix fixed
    # across rows so the variable blocks start at aligned tab stops.
    shared = rng.choice(("", "👍🏽\t", "👩‍💻\t"))
    first, second, third = [shared + "".join(rng.choices(blocks, k=widths)) for _ in range(3)]
    if layout % 3 == 0:
        second = third = first

    # Each block advances four display cells from a multiple of four.
    rows = [first + " TAG", second + " TAG", third + " TAG"]
    start = 0
    if scenario == 1:
        rows = [rows[0], second + "\tTAB", third + "界WIDE", "short", rows[1], rows[2]]
    elif scenario == 2:
        start = 2
    elif scenario == 7:
        rows[1] = "short"
    prefix = (first, second, third)[start]
    cursor = len(eol.join((*rows[:start], prefix + " ")).encode("utf-8"))
    actions = (
        ("C",), ("2C",), ("2<A-C>",), ("v", "2l", "C"),
        ("v", "2l", "<A-;>", "C"), ("v", "gj", "gj", "k"),
        ("gj", "k", "C"), ("v", "gj", "gj"),
    )[scenario]
    text = eol.join(rows) + (eol if layout // 2 % 2 else "")
    return Case(text, actions, cursor_byte=cursor, logical_lines=True)


def layout_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    if scenario < 4:
        fragments = ("a", "  ", "é", "界", "é", "∀")
        rows = []
        for _ in range(rng.randint(2, 6)):
            fields = ["".join(rng.choices(fragments, k=rng.randint(1, 6))) for _ in range(rng.randint(1, 5))]
            rows.append("=x ".join(fields) + "=y")
        setup = ((), ("<A-;>",), ("v",), (")",))[scenario]
        tail = ((), (), ("u",), ("u", "U"))[scenario]
        actions = ("%", "s[=]<ret>", *setup, "&", *tail)
    else:
        rows = [
            rng.choice(("", "  ", "\t")) + f"AX{i} {rng.choice(FRAGMENTS)} "
            for i in range(rng.randint(3, 7))
        ]
        if layout % 3 == 0:
            rows.insert(1, rng.choice(("", "  ", "\t")))
        if scenario == 7:
            rows.append("tail")
        actions = (
            ("J",), ("%", "J"), ("%", "<A-J>"), ("%", f"s{EDIT_TARGET}<ret>", ")", "<A-J>"),
        )[scenario - 4]
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, actions)


def alignment_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    fragments = ("a", "  ", "é", "é", "漢", "\t")
    if scenario == 4:
        marks, pattern = ("\t", "="), r"[\t=]"
        fragments = fragments[:-1]
    elif scenario == 5:
        marks, pattern = ("X界", "X="), "X[=界]"
    else:
        marks, pattern = ("=", "界"), "[=界]"

    rows = []
    for _ in range(1 if scenario == 6 else rng.randint(2, 6)):
        cells = []
        for _ in range(rng.randint(2, 9)):
            prefix = "".join(rng.choices(fragments, k=rng.randint(0 if scenario == 2 else 1, 6)))
            cells.append(prefix + rng.choice(marks))
        rows.append("".join(cells) + " end")

    setup = ("v", "<A-;>") if scenario in (1, 3) else ("v",) if scenario in (2, 6) else ()
    primary = (")",) if scenario in (3, 7) else ()
    history = ((), ("u",), ("u", "U"))[(layout + scenario) % 3]
    text = eol.join(rows) + (eol if layout // 2 % 2 else "")
    return Case(text, ("%", f"s{pattern}<ret>", *primary, *setup, "&", *history))


def join_case(rng, index):
    layout, scenario = divmod(index, 16)
    eol = "\r\n" if layout % 2 else "\n"
    final_newline = layout // 2 % 2 == 0
    indent = rng.choice(("", " ", "\t", " \t"))
    first, second = rng.choices(("é", "界", "é", "word"), k=2)
    filename = None
    if scenario in (0, 1, 2):
        rows = [f"join {first}"]
        setup = ((), ("v", "l"), ("v", "l", "<A-;>"))[scenario]
    elif scenario in (3, 4, 5):
        rows = [f"join {first} ", indent, f"{indent}{second}", "tail"]
        setup = (("v", "2j"), ("v", "2j", "<A-;>"), ("%",))[scenario - 3]
    elif scenario in (6, 7):
        rows = [f"join {first}", indent, "tail"]
        setup = ("v",) if scenario == 6 else ()
    elif scenario in (8, 9):
        rows = [f"AX {first} AX", f"{indent}{second}", "AX AX", indent, "AX", "tail"]
        setup = ("%", "sAX<ret>", ")", "v")
    elif scenario in (10, 11):
        filename = "fixture.rs"
        rows = [f"/// {first}", f"{indent}/// {second}", "// new", "\t// same", "plain", " // tail"]
        setup = ("%", "v", "<A-;>") if scenario == 10 else ("%",)
    else:
        if scenario < 14:
            rows = ["AX", indent + " ", f"{indent} {first}", "AX"]
            pattern = r"AX|^[ \t]+"
        else:
            rows = ["AX", "", second, "tail"]
            pattern = r"AX|\r?\n"
        direction = ("<A-;>",) if scenario % 2 else ()
        setup = ("%", f"s{pattern}<ret>", "v", *direction)
    keys = "<A-J>" if (layout // 4 + scenario) % 2 else "J"
    text = eol.join(rows) + (eol if final_newline else "")
    history = ((), ("u",), ("u", "U"))[(layout + scenario) % 3]
    return Case(text, (*setup, keys, *history), filename=filename)


def rotation_case(rng, index):
    text = edit_fixture(rng, index)
    length = len(re.findall(EDIT_TARGET, text))
    direction = EDIT_ROTATIONS[index % len(EDIT_ROTATIONS)]
    count = rng.choice((1, 2, length - 1, length, length + 2))
    setup = EDIT_SELECTION_VARIANTS[index % len(EDIT_SELECTION_VARIANTS)]
    actions = ("%", f"s{EDIT_TARGET}<ret>", *setup, f"{count}{direction}", *UNDO_ROUNDTRIP)
    return Case(text, actions, edit_pattern=EDIT_TARGET)


def adjacent_rotation_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    tokens = ("A", "B", "CC", "界", "é", "😀", "X7")
    pattern = "|".join(tokens)
    if scenario < 5:
        rows = []
        for _ in range(rng.randint(2, 5)):
            runs = ["".join(rng.choices(tokens, k=rng.randint(2, 7))) for _ in range(rng.randint(1, 3))]
            rows.append(" ! ".join(runs))
    elif scenario == 5:
        rows = ["qAB", "C D", "last row"]
        pattern = r"A|B\r?\nC|D"
    elif scenario == 6:
        rows = ["a", "bc"]
        pattern = r"a|b|c|\r?\n"
    else:
        rows = ["éab"]
        pattern = "é|ab"

    setup = ("%", f"s{pattern}<ret>")
    if layout % 3 == 1:
        setup += (")", "<A-;>")
    elif layout % 3 == 2:
        setup += (")", "v")
    counts = ("", "2", "", "99", "3", "", "", "")[scenario]
    direction = "<A-)>" if (layout + scenario) % 2 == 0 else "<A-(>"
    tail = ("u", "U") if layout % 4 == 3 else ()
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, (*setup, counts + direction, *tail))


def primary_rotation_case(rng, index):
    layout, scenario = divmod(index, 6)
    text = edit_fixture(rng, index)
    if scenario == 5:
        setup = ("%", "<A-s>")
        length = len(text.splitlines())
    else:
        setup = ("%", f"s{EDIT_TARGET}<ret>")
        length = len(re.findall(EDIT_TARGET, text))
    if layout % 2:
        setup += ("<A-;>",)
    if layout % 3 == 2:
        setup += ("v",)

    count = rng.choice((1, 2, length - 1, length, length + 2))
    rotate = (f"{count})", ")", f"{count}(", ")")
    tail = (
        (),
        (";", "("),
        ("r界", ")", "u"),
        ("i界x<backspace>é<esc>", ")"),
        ("<A-)>", "("),
        (")",),
    )[scenario]
    return Case(text, (*setup, *rotate, *tail))


def counted_history_case(rng, index):
    layout, scenario = divmod(index, 8)
    text = edit_fixture(rng, index)
    setup = ("%", f"s{EDIT_TARGET}<ret>")
    if layout % 2:
        setup += ("<A-;>",)
    if layout % 3 == 1:
        setup += (")",)

    edits = ("~", "~", "~") if scenario != 6 else ("~", "i界x<backspace>é<esc>", "~")
    navigation = (
        ("2u",),
        ("2u", "2U"),
        ("99u", "2U"),
        ("3u", "99U"),
        ("2u", "r界", "99U"),
        (")", "2u", "2U"),
        ("2u", "U"),
        ("2u", "2U", "99u"),
    )[scenario]
    mode = ("v",) if layout % 3 == 2 else ()
    return Case(text, (*setup, *edits, *mode, *navigation))


def selection_commands_case(rng, index):
    layout, scenario = divmod(index, 8)
    text = edit_fixture(rng, index)
    split_lines = layout % 4 == 3
    length = len(text.splitlines()) if split_lines else len(re.findall(EDIT_TARGET, text))
    count = rng.choice((1, length - 1, length, length + 1, length * 2 + 1))
    commands = (
        ("<A-;>",),
        ("<A-:>",),
        (";",),
        ("<A-,>",),
        ("<A-,>", "<A-;>"),
        ("<A-:>", ";"),
        (f"{count}(",),
        (f"{count})",),
    )
    if layout % 5 == 0 and scenario in (1, 2):
        return Case(text, commands[scenario])
    setup = ("%", "<A-s>") if split_lines else ("%", f"s{EDIT_TARGET}<ret>")
    if layout % 2:
        setup += (rng.choice(("(", ")")),)
    if layout % 3:
        setup += ("<A-;>",)
    if layout % 4 >= 2:
        setup += ("v",)
    return Case(text, (*setup, *commands[scenario]))


def line_insert_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    sources = [f"SRC{row} {rng.choice(FRAGMENTS)}" for row in range(2)]
    target_count = 0
    rows = []
    for _ in range(rng.randint(2, 5)):
        width = rng.randint(1, 4)
        tags = [f"TAG{column}" for column in range(target_count, target_count + width)]
        target_count += width
        rows.append(rng.choice(("", "\t", "é ")) + " | ".join(tags))

    # Keep a physical row after every target. Final-newline behavior at EOF
    # has separate fixtures, so it cannot obscure a range-tracking difference.
    text = eol.join((*sources, *rows, "tail")) + (eol if layout // 2 % 2 == 0 else "")
    setup = rng.choice(((), (")",), ("<A-;>",), ("<A-;>", ")")))
    targets = ("%", "sTAG[0-9]+<ret>", *setup)
    count = rng.randint(1, 3)
    if scenario < 5:
        yank = ("%", "sSRC[0-9]+<ret>", "x", '"ay')
        mode = ("v",) if scenario == 4 else ()
        direction = "p" if scenario % 2 == 0 else "P"
        actions = (*yank, *targets, *mode, '"a', f"{count}{direction}")
    else:
        direction = "]<space>" if scenario % 2 else "[<space>"
        actions = (*targets, f"{count}{direction}")
    tail = ((), ("u",), ("u", "U"))[layout % 3]
    return Case(text, actions + tail)


def line_paste_eof_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    final_newline = layout // 2 % 2 != 0
    payload = rng.choice(("é", "界", "é", "word"))
    source = (f"SRC {payload}", "", "MIX")
    targets = ("TAG1 first", "TAG2  TAG3  TAG4")
    text = eol.join((*source, *targets)) + (eol if final_newline else "")
    if scenario in (4, 5):
        yank = ("%", r"sSRC[^\r\n]*\r?\n|MIX<ret>", '"ay')
    elif scenario == 6:
        yank = ("%", r"sSRC[^\r\n]*\r?\n\r?\n<ret>", '"ay')
    else:
        yank = ("%", "sSRC<ret>", "x", '"ay')
    pattern = "TAG[0-9]+" if scenario in (2, 3, 4, 5) else "TAG2"
    setup = ("<A-;>", ")") if scenario in (3, 5) else ()
    mode = ("v",) if scenario in (1, 3, 5) else ()
    direction = "P" if scenario == 7 else "p"
    count = rng.randint(1, 3)
    history = ((), ("u",), ("u", "U"))[(layout + scenario) % 3]
    return Case(text, (*yank, "%", f"s{pattern}<ret>", *setup, *mode, '"a', f"{count}{direction}", *history))


def line_break_case(rng, index):
    layout, scenario = divmod(index, 12)
    eol = "\r\n" if layout % 2 else "\n"
    final_newline = layout // 2 % 2 == 0
    first, last = rng.choices(("é", "界", "é", "plain"), k=2)
    if scenario < 2:
        text = "" if scenario == 0 else eol
        setup = ("v", "%") if layout % 3 == 0 else ()
    elif scenario < 6:
        rows = [first] if layout % 3 == 0 else [first, last]
        text = eol.join(rows) + (eol if final_newline else "")
        setup = ((), ("%",), ("v", "%"), ("v", "%", "<A-;>"))[scenario - 2]
    else:
        rows = [f"AX {first} AX", "", f"  AX {last}", "\tAX AX"]
        if scenario in (8, 9):
            setup = ("%", "<A-s>", "v")
        elif scenario in (10, 11):
            setup = ("%", r"s\r?\n<ret>", "<A-;>", ")")
        else:
            setup = ("%", "sAX<ret>", ")", "v")
        text = eol.join(rows) + (eol if final_newline else "")
    direction = "]<space>" if (layout // 4 + scenario) % 2 else "[<space>"
    count = rng.randint(1, 4)
    history = ((), ("u",), ("u", "U"))[(layout + scenario) % 3]
    return Case(text, (*setup, f"{count}{direction}", *history))


def trim_case(rng, index):
    layout, scenario = divmod(index, 4)
    eol = "\r\n" if layout % 2 else "\n"
    edges = (" ", "   ", "\t", " \t  ")
    rows = [
        f"{rng.choice(edges)}TRIM{number} {rng.choice(FRAGMENTS)}{rng.choice(edges)}"
        for number in range(rng.randint(2, 6))
    ]
    if scenario < 2:
        rows.insert(0, "  ")
        rows.append("\t")
        actions = ("%",)
    else:
        # The last option also selects a whitespace-only range to be dropped.
        pattern = r"[ \t]+TRIM[^\r\n]*"
        if scenario == 3:
            pattern += r"|^[ \t]+\r?\n"
        rows.append("  ")
        rows.append("tail")
        actions = ("%", f"s{pattern}<ret>")
    if layout % 3 == 1:
        actions += ("<A-;>",)
    elif layout % 3 == 2:
        actions += ("v",)
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, actions + ("_",))


def unicode_trim_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    spaces = (" ", "\t", "\u0085", "\u00a0", "\u1680", *map(chr, range(0x2000, 0x200B)),
              "\u2028", "\u2029", "\u202f", "\u205f", "\u3000")

    def padding():
        return "".join(rng.choices(spaces, k=rng.randint(2, 8)))

    if scenario == 0:
        edge_rows = 70 if layout % 4 == 3 else 1
        rows = [padding() for _ in range(edge_rows)]
        rows.append(padding() + rng.choice(FRAGMENTS) + padding())
        rows.extend(padding() for _ in range(edge_rows))
        actions = ("%",)
    elif scenario == 1:
        rows = [padding() + " \u0301" + rng.choice(FRAGMENTS) + "\u00a0\u0301" + padding()]
        actions = ("%", "<A-;>")
    elif scenario == 2:
        rows = [padding() + "\0 " + rng.choice(FRAGMENTS) + " \0" + padding()]
        actions = ("%",)
    elif scenario == 3:
        rows = [padding() + "\u200b" + rng.choice(FRAGMENTS) + "\ufeff" + padding()]
        actions = ("%",)
    elif scenario == 4:
        rows = [padding() for _ in range(rng.randint(2, 5))]
        actions = ("%", "v")
    elif scenario == 5:
        rows = ["A" + " " * rng.randint(2, 8) + "B"]
        actions = ("%", "sA| +|B<ret>", ")", "<A-;>")
    elif scenario == 6:
        rows = [" " * rng.randint(2, 8) for _ in range(rng.randint(3, 5))]
        actions = ("%", "s +<ret>", ")", "v")
    else:
        rows = ["L" + padding() + "界" + padding() + "R"]
        actions = ("%", "s[^LR]+<ret>", "<A-;>", "v")

    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, actions + ("_",))


def indentation_case(rng, index):
    layout, scenario = divmod(index, 12)
    eol = "\r\n" if layout % 2 else "\n"
    rows = []
    targets = []
    for group in range(rng.randint(2, 4)):
        rows.append(f"HEADER{group}")
        rows.extend(("", rng.choice(("    ", "\t", " \t")) + "outer " + rng.choice(FRAGMENTS)))
        targets.append(len(rows))
        rows.append(rng.choice(("        ", "    \t", "\t\t", " \t    ")) + f"TARGET{group} " + rng.choice(FRAGMENTS))
        if scenario == 4 and layout % 2:
            for _ in range(12):
                prefix = rng.choice(("    ", "\t", "    \t", "\t\t", " \t        "))
                rows.append(prefix + f"TARGET{group} " + rng.choice(FRAGMENTS))
        rows.extend(("", rng.choice(("    ", "\t")) + "outer " + rng.choice(FRAGMENTS)))
    rows.extend(("", "  ", ""))
    if scenario == 10:
        rows = ["header", "        \u0301x", "        TARGET0", ""]
        cursor = 2
    else:
        cursor = targets[0] if scenario == 11 else rng.choice(targets)
    eol_at_end = eol if layout // 2 % 2 == 0 else ""
    if not eol_at_end:
        rows.pop()
    if scenario <= 3:
        actions = (("mii", "mai", "2mii", "3mai")[scenario],)
    elif scenario <= 6:
        setup = ("%", "sTARGET[0-9]+<ret>", ")")
        modifier = ((), ("<A-;>",), ("<A-;>", "v"))[scenario - 4]
        actions = (*setup, *modifier, "mii")
    elif scenario == 7:
        actions = ("j", rng.choice(("mai", "mii")))
    elif scenario == 8:
        actions = ("mai", "mai")
    elif scenario == 9:
        actions = ("2mii", "<A-.>")
    elif scenario == 10:
        actions = ("mii",)
    else:
        actions = ("%", r"sTARGET0[^\r\n]*\r?\n\r?\n<ret>", "mii")
    cursor_byte = len((eol.join(rows[:cursor]) + eol).encode()) if cursor else 0
    return Case(eol.join(rows) + eol_at_end, actions, cursor_byte=cursor_byte, indent_size=4)


def paragraph_case(rng, index):
    layout, scenario = divmod(index, 24)
    eol = "\r\n" if layout % 2 else "\n"
    if scenario in (12, 13):
        first, last = rng.sample(FRAGMENTS, 2)
        rows = [first, "", last]
        if scenario == 12:
            rows.extend([""] * rng.randint(2, 5))
            return Case(eol.join(rows), ("]p", "]p"))
        return Case(eol.join(rows), ("]p",))
    rows = []
    starts = []
    paragraphs = rng.randint(5, 7)
    for paragraph in range(paragraphs):
        starts.append(len(rows))
        height = rng.randint(2, 6)
        if layout % 6 == 5 and paragraph == 1:
            height = rng.randint(125, 140)
        rows.extend(f"TAG{paragraph} {rng.choice(FRAGMENTS)}" for _ in range(height))
        if paragraph + 1 < paragraphs or rng.choice((False, True)):
            rows.extend([""] * rng.randint(1, 4))
    text = eol.join(rows) + (eol if layout % 4 < 2 else "")
    count = rng.randint(2, 3)
    actions = (
        ("mip",), ("map",), (f"{count}mip",), (f"{count}map",), ("]p",),
        ("v", "[p"), ("v", "]p"), ("k", "mip"),
        ("mip",), ("map",), ("]p",), (f"{count}mip",),
        (), (),
        (f"{count}]p",), (f"{count}[p",),
        ("v", f"{count}]p"), ("v", f"{count}[p"),
        ("2]p", "2<A-.>"), ("2[p", "2<A-.>"),
        ("2]p", "<A-gt>"), ("]p", "v", "2<A-.>", "<A-gt>"),
        (")", "2]p", "<A-.>"), ("k", f"{count}]p"),
    )[scenario]
    if scenario in (8, 9, 10, 11, 22):
        return Case(text, ("%", "sTAG[0-9]+<ret>", *actions))
    if scenario in (14, 18, 20):
        start = starts[0]
    elif scenario in (15, 17, 19):
        start = starts[4] + 1
    elif scenario in (7, 23):
        # Move up to the last blank line from the first line of a paragraph.
        start = starts[2]
    else:
        start = starts[1] + 1
    cursor = len(eol.join(rows[:start + 1]).encode("utf-8")) - len(rows[start].encode("utf-8")) + 1
    return Case(text, actions, cursor_byte=cursor)


def clone_case(rng, index):
    layout, scenario = divmod(index, 11)
    eol = "\r\n" if layout % 2 else "\n"
    if scenario == 10:
        # Moving to a short line preserves a desired column until C resets it.
        rows = ("\t  TAG", rng.choice(("x", "é", "界")), "\t  NEXT", "\t  LAST")
        keys = ("j", rng.choice(("C", "2C", "<A-C>")), rng.choice(("j", "k")))
        return Case(eol.join(rows), keys, cursor_byte=3)
    markers = rng.sample(FRAGMENTS, 2)
    # All prefixes below occupy four cells. The remaining text varies in
    # byte length, and some lines end before or inside the requested column.
    wide = ("    ", "\t", "界界", "éééé")
    short = ("", "a", "é", "界")
    rows = [f"{rng.choice(wide)}TAG {rng.choice(markers)}" for _ in range(rng.randint(7, 12))]
    actions = ()
    start = 0
    prefix = rows[start].split("TAG")[0]
    count = rng.randint(2, 4)
    if scenario in (0, 1):
        for row in range(1, len(rows) - 1, 2):
            rows[row] = rng.choice(short)
        if scenario == 1:
            start = len(rows) - 1
            prefix = rows[start].split("TAG")[0]
        actions = (f"{count}C" if scenario == 0 else f"{count}<A-C>",)
    elif scenario in (2, 3):
        # The first candidate has the column inside a tab. The second
        # has it at the start of a grapheme.
        rows[0] = "  TAG text"
        rows[1] = "\tTAG text"
        rows[2] = "界TAG text"
        prefix = "  "
        actions = ("w",) if scenario == 2 else ("w", "<A-;>")
        actions += ("C",)
    elif scenario == 4:
        rows[0] = "éTAG text"
        rows[1] = "界TAG text"
        rows[2] = "aTAG text"
        prefix = "é"
        actions = ("C",)
    elif scenario == 5:
        actions = ("v", "j", "l", f"{count}C")
    elif scenario == 8:
        start = rng.randint(2, len(rows) - 1)
        prefix = rows[start].split("TAG")[0]
        actions = ("v", "k", "l", f"{count}<A-C>")
    elif scenario == 9:
        actions = (f"{count}C", "d")
        if layout % 3:
            actions += ("u",)
        if layout % 3 == 2:
            actions += ("U",)
    else:
        rows[0] = f"{rng.choice(wide)}TAG1 text"
        rows[-1] = f"{rng.choice(wide)}TAG2 text"
        move = f"{count}C" if scenario == 6 else f"{count}<A-C>"
        actions = ("%", "sTAG[12]<ret>", ")", move)
        text = eol.join(rows) + (eol if layout % 4 < 2 else "")
        return Case(text, actions)

    text = eol.join(rows) + (eol if layout % 4 < 2 else "")
    cursor = len(eol.join([*rows[:start], prefix]).encode("utf-8"))
    return Case(text, actions, cursor_byte=cursor)


def split_lines_case(rng, index):
    layout, scenario = divmod(index, 6)
    eol = "\r\n" if layout % 2 else "\n"
    rows = [f"TAG {rng.choice(FRAGMENTS)}" for _ in range(rng.randint(4, 8))]
    rows.insert(rng.randrange(1, len(rows)), "")
    rows.insert(rng.randrange(1, len(rows)), rng.choice(("", " ", "\t")))
    text = eol.join(rows) + (eol if layout % 4 < 2 else "")
    setup = (
        (),
        ("<A-;>",),
        ("v",),
        (r"sTAG[^\r\n]*\r?\n<ret>", ")"),
        (r"s\r?\n<ret>",),
        (r"sAG[^\r\n]*\r?\nT<ret>",),
    )[scenario]
    return Case(text, ("%", *setup, "<A-s>"))


def regex_selection_case(rng, index):
    layout, scenario = divmod(index, 12)
    eol = "\r\n" if layout % 2 else "\n"
    rows = [
        f"TAG{number} α{rng.choice(FRAGMENTS)} | {'keep' if number % 2 == 0 else 'drop'} "
        f"| β{rng.choice(FRAGMENTS)}"
        for number in range(rng.randint(3, 7))
    ]
    text = eol.join(rows) + (eol if layout % 4 < 2 else "")
    whole_rows = ("%", r"s^TAG[^\r\n]*<ret>")
    adjacent = ("%", "sT|AG[0-9]+<ret>")
    actions = (
        (*whole_rows, "Kkeep<ret>"),
        (*whole_rows, "<A-K>drop<ret>"),
        (*whole_rows, "<A-;>", "Kkeep<ret>"),
        (*whole_rows, "K^TAG[0-9]+<ret>"),
        ("%", r"sTAG0[^\r\n]*\r?\nTAG1<ret>", r"K\r?\nTAG1<ret>"),
        ("%", "skeep|drop<ret>", "K^keep<ret>"),
        (*whole_rows, r"S \| <ret>"),
        ("%", r"S\r?\n<ret>"),
        (*whole_rows, r"S \| <ret>", "Kkeep<ret>"),
        (*adjacent, "<A-_>"),
        (*adjacent, "<A-;>", ")", "<A-_>"),
        (*adjacent, "<A-;>", "<A-minus>"),
    )[scenario]
    return Case(text, actions)


def linewise_case(rng, index):
    layout, scenario = divmod(index, 17)
    eol = "\r\n" if layout % 2 else "\n"
    count = rng.randint(2, 4)
    # Text fixtures use matching 4-space indentation in both editors.
    rows = [
        f"{' ' * (4 * rng.randrange(3))}TAG{row} {rng.choice(FRAGMENTS)}"
        for row in range(rng.randint(6, 10))
    ]
    rows.insert(3, "")
    text = eol.join(rows) + (eol if layout % 4 < 2 else "")
    steps = (
        ("x", f"{count}x"),
        ("j", "x", "<A-;>", f"{count}x"),
        ("l", "v", "2j", "X"),
        ("j", "v", "k", "X"),
        ("l", "v", "j", "<A-x>"),
        ("l", "v", "3j", "<A-x>"),
        ("%", "sTAG[0246]<ret>", f"{count}<gt>"),
        ("%", "sTAG[0246]<ret>", f"{count}<lt>"),
        ("j", "v", "4j", f"{count}<gt>", "u"),
        ("%", "sTAG[012]<ret>", f"{count}<gt>", "u", "U"),
        ("%", "sTAG[012]<ret>", "<A-;>", "X"),
        ("%", "sTAG[0246]<ret>", ")", "v", f"{count}<gt>"),
        ("%", "sTAG|[0-9]+<ret>", "<A-;>", ")", "X"),
        ("%", "sTAG[0246]<ret>", ")", "gh"),
        ("j", "w", "v", "gh"),
        (f"{count}gg",),
        ("%", "sTAG[0246]<ret>", ")", f"{count}gg"),
    )[scenario]
    return Case(text, steps, indent_size=4)


def indent_blank_case(rng, index):
    layout, scenario = divmod(index, 4)
    eol = "\r\n" if layout % 2 else "\n"
    blanks = ("", " ", "  \t", "\u00a0", "\u3000")
    rows = ["AX " + rng.choice(FRAGMENTS), *rng.sample(blanks, 3), "AX tail"]
    if scenario == 0:
        setup = ("%",)
    elif scenario == 1:
        setup = ("v", "%", "<A-;>")
    elif scenario == 2:
        setup = ("%", "<A-s>", ")")
    else:
        rows = list(rng.sample(blanks, 3))
        setup = ("v", "%")
    text = eol.join(rows) + (eol if layout // 2 % 2 else "")
    history = ((), ("u",), ("u", "U"))[(layout + scenario) % 3]
    return Case(text, (*setup, f"{rng.randint(1, 3)}<gt>", *history), indent_size=4)


def line_boundary_insert_case(rng, index):
    layout, scenario = divmod(index, 11)
    eol = "\r\n" if layout % 2 else "\n"
    text = eol.join(f" TAG {rng.choice(FRAGMENTS)} TAG  " for _ in range(rng.randint(2, 5)))
    if layout % 4 < 2:
        text += eol
    operation = ("I" if layout % 3 == 0 else "A") + "界x<backspace>é<esc>"
    if scenario == 10:
        text = eol.join(("tag", "", "tail"))
        setup = ("j",)
    elif scenario >= 6:
        text = f"tag{eol}"
        setup = ("C",) if scenario in (6, 9) else ("C", "(", "<A-,>")
        if scenario == 9:
            operation = "I<esc>"
    else:
        setup = (
            (), ("j",), ("%", "sTAG<ret>"),
            ("%", "sTAG<ret>", "<A-;>"), ("%", "sTAG<ret>", ")"), ("j",),
        )[scenario]
    undo = ("u",) if scenario in (1, 4, 7) else ("u", "U") if scenario in (5, 8) else ()
    return Case(text, (*setup, operation, *undo), indent_size=4)


def search_case(rng, index):
    token = rng.choice(("tag", "é", "∀", "界", "é", "👩‍💻"))
    layout, scenario = divmod(index, 8)
    layout, multiline = divmod(layout, 2)
    backward = scenario in (1, 3, 5)
    eol = "\r\n" if layout % 2 else "\n"
    if multiline:
        prefix = rng.choice(("", "  ", "β "))
        rows = ("xtag", f"{token} sep", f"{prefix}tag", f"{token} next", "tag", f"{token} x")
        pattern = rf"tag\r?\n{token}"
        cursor = len(eol.join(rows).encode("utf-8")) - 1 if backward else None
    else:
        first = f"{token} {token}x" if backward else f"x{token} {token}"
        middle = f"{rng.choice(('', '  ', 'β '))}{token} {token}"
        rows = (first, middle, f"{token} x")
        pattern = token
        cursor = len(first.encode("utf-8")) - 1 if backward else None
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    prompt = ("?" if backward else "/") + pattern
    if scenario in (2, 3):
        first_repeat, second_repeat = ("N", "n") if backward else ("n", "N")
        actions = (prompt + "<ret>", rng.choice(("", "2", "3")) + first_repeat,
                   rng.choice(("", "2", "3")) + second_repeat)
    elif scenario in (4, 5):
        actions = (prompt + "<esc>",)
    elif scenario == 6:
        actions = (f'"a{prompt}<ret>', "/absent<esc>", '"an')
    elif scenario == 7:
        actions = ("v", prompt + "<ret>")
    else:
        actions = (prompt + "<ret>",)
    return Case(text, actions, cursor_byte=cursor)


def motion_repeat_case(rng, index):
    layout, scenario = divmod(index, 8)
    needle = rng.choice(("x", "é", "∀", "界", "β"))
    separator = rng.choice(("ab", " ", "薄", "é"))
    row = "MARK " + (separator + needle) * 18 + separator + "."
    eol = "\r\n" if layout % 2 else "\n"
    text = eol.join((row, row, row)) + (eol if layout // 2 % 2 == 0 else "")
    count, repeats = rng.randint(1, 3), rng.randint(2, 3)
    kind = ("f", "t", "F", "T")[scenario % 4]
    cursor = len(row.encode("utf-8")) - 1 if kind.isupper() else None
    setup = ("v",) if scenario in (1, 3) else ()
    if scenario >= 4:
        edge = ("gl",) if kind.isupper() else ()
        setup = ("%", "sMARK<ret>", ")", *edge)
    tail = ((), ("<A-gt>",), ("<A-gt>", "<A-.>"))[layout % 3]
    keys = (*setup, f"{count}{kind}{needle}", f"{repeats}<A-.>", *tail)
    return Case(text, keys, cursor_byte=cursor)


def character_find_case(rng, index):
    layout, scenario = divmod(index, 14)
    eol = "\r\n" if layout % 2 else "\n"
    base, mark = rng.choice((("e", "\u0301"), ("a", "\u0308"), ("o", "\u0302")))
    cell = base + mark
    cursor = None
    if scenario <= 2:
        rows = [f"x {cell}", f"\t{base} {base} !"]
        commands = (f"f{base}", f"2f{base}", f"2F{base}")
        keys = (commands[scenario],)
        if scenario == 2:
            cursor = len(eol.join(rows).encode()) - 1
    elif scenario in (3, 4):
        rows = [f"x{cell}{base} {cell}!"]
        keys = (f"{'t' if scenario == 3 else 'T'}{mark}",)
        if scenario == 4:
            cursor = len(rows[0].encode()) - 1
    elif scenario == 5:
        rows = [f"x{cell}\t{cell}\t."]
        if layout % 4 == 3:
            rows = [f"x{cell}"] * rng.randint(140, 180) + rows
        keys = ("2f<tab>",)
    elif scenario == 6:
        rows = ["xy", f"{cell}{base} !"]
        keys = ("2l", f"t{mark}")
    elif scenario == 7:
        rows = [f"start {base}", "end"]
        cursor = len((rows[0] + eol).encode())
        keys = (f"T{base}",)
    elif scenario in (8, 9):
        rows = [f"x{cell}", "middle", "end"]
        keys = (rng.choice(("f<ret>", "2t<ret>")),) if scenario == 8 else (rng.choice(("F<ret>", "T<ret>")),)
        if scenario == 9:
            cursor = len((rows[0] + eol + rows[1][:2]).encode())
    elif scenario == 10:
        rows = [f"MARK{cell} {base} {cell} {base} "] * rng.randint(2, 4)
        if layout % 3 == 1:
            rows = ["".join(rows)] * 2
        keys = ("%", "sMARK<ret>", ")", "v", f"2f{base}")
    elif scenario == 11:
        rows = [f"TAG {cell}", f"TAG {base}."]
        keys = ("%", "sTAG<ret>", ")", "<A-;>", f"f{mark}")
    elif scenario == 12:
        rows = [f"x\0{cell} {base}", f"{base}\0{cell}."]
        keys = (f"3f{base}",)
    else:
        rows = [f"x {' '.join((cell, base, cell) * rng.randint(22, 70))} ."]
        keys = (f"{rng.randint(11, 18)}f{base}", "2<A-.>", "<A-gt>")
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    return Case(text, keys, cursor_byte=cursor)


def jumplist_case(rng, index):
    tags = rng.sample(range(1000), 5)
    rows = [f"start {rng.choice(FRAGMENTS)} tag{tag} end" for tag in tags]
    layout, scenario = divmod(index, 7)
    eol = "\r\n" if layout % 2 else "\n"
    text = eol.join(rows) + (eol if layout // 2 % 2 == 0 else "")
    save, back, forward = "<C-s>", "<C-o>", "<C-i>"
    # Local motions keep the saves explicit. Vary range direction and the
    # primary of both regex and vertically cloned selections.
    selection = rng.choice((
        ("w", "<A-;>"), ("w",),
        ("%", "stag[0-9]+<ret>", rng.choice((")", "<A-;>"))),
        ("C", rng.choice((")", "<A-;>"))),
    ))
    saved = ("l", save, "j", *selection, save)
    live = (";", "l")
    if scenario == 0:
        moves = tuple(rng.choice(("", "2", "99")) + rng.choice((back, forward)) for _ in range(4))
        actions = (*saved, *live, "2" + back, forward, forward, *moves)
    elif scenario == 1:
        actions = (*saved, *live, "2" + back, ";", "j", save, "l", back, forward)
    elif scenario == 2:
        actions = (*saved, save, *live, back, save, "l", back, forward)
    elif scenario == 3:
        # Edit above both saved destinations, then visit the shifted selections.
        insert = rng.choice(("界", "é", "é", "👩‍💻"))
        actions = ("j", save, "j", "w", "<A-;>", save, "2k", f"i{insert}<esc>;", back, back, "2" + forward)
    elif scenario == 4:
        actions = (*saved, f":e {JUMPLIST_TARGET}<ret>", "j", back, forward)
    elif scenario == 6:
        replacement = rng.choice(("界", "é", "∀", "薄"))
        actions = (f"r{replacement}", f":e {JUMPLIST_TARGET}<ret>", "rX", "gm", "gm")
    else:
        # Delete saved ranges, leaving their tracking marks at the deletion points.
        variant = rng.choice(EDIT_SELECTION_VARIANTS)
        actions = ("%", "stag[0-9]+<ret>", *variant, save, "d", ",", back)
    return Case(text, actions, jumplist=True)


def jumplist_replacement_case(rng, index):
    layout, scenario = divmod(index, 8)
    eol = "\r\n" if layout % 2 else "\n"
    final_newline = layout // 2 % 2 == 0
    payload = rng.choice(("new", "é", "界é", "longer"))
    source = [payload + " source"]
    targets = ["TAG target"]
    yank_pattern, replace_pattern, saved_pattern = payload, "TAG", "TAG"
    if scenario == 4:
        targets.append("TAG again")
    elif scenario == 5:
        targets = ["xTAGx target"]
        saved_pattern = "xTAGx"
    elif scenario == 6:
        source = [payload, "PAYLOAD source"]
        yank_pattern = rf"{payload}\r?\nPAYLOAD"
    elif scenario == 7:
        targets = ["TAG", "END target"]
        replace_pattern = saved_pattern = r"TAG\r?\nEND"
    text = eol.join((*source, *targets, "last row", "tail")) + (eol if final_newline else "")
    setup = ("%", f"s{yank_pattern}<ret>", '"ay', "%", f"s{saved_pattern}<ret>")
    direction = ("<A-;>",) if scenario in (1, 4, 7) else ()
    select_edit = ("%", f"s{replace_pattern}<ret>") if scenario == 5 else ()
    history = ("u",) if scenario == 2 else ("u", "U") if scenario == 3 else ()
    return Case(text, (*setup, *direction, "<C-s>", *select_edit, '"aR', *history, ";", "j", "<C-o>"), jumplist=True)


def jumplist_mode_case(rng, index):
    layout, scenario = divmod(index, 5)
    eol = "\r\n" if layout % 2 else "\n"
    rows = [f"start {rng.choice(FRAGMENTS)} tag{row}" for row in range(4)]
    text = eol.join(rows) + (eol if layout // 2 % 2 else "")
    save, back, forward = "<C-s>", "<C-o>", "<C-i>"
    if scenario == 4:
        # Changing mode at the saved location should not add a live duplicate.
        return Case(text, ("l", save, "j", "l", save, "v", back, forward), jumplist=True)
    if scenario < 2:
        saved = ("v", "2l", save, "<esc>")
    else:
        saved = ("l", save)
    move = (";", "j", "l") if scenario % 2 == 0 else (f":e {JUMPLIST_TARGET}<ret>", "j", "l")
    mode = ("v", "2l") if scenario >= 2 else ()
    return Case(text, (*saved, *move, *mode, back, forward), jumplist=True)


def jumplist_split_case(rng, index):
    layout, scenario = divmod(index, 4)
    horizontal = layout % 2 == 0
    eol = "\r\n" if layout // 2 % 2 else "\n"
    rows = [f"start {rng.choice(FRAGMENTS)} tag{tag} end" for tag in rng.sample(range(1000), 5)]
    text = eol.join(rows) + (eol if layout // 4 % 2 else "")
    split = "<C-w>s" if horizontal else "<C-w>v"
    focus_source = "<C-w>k" if horizontal else "<C-w>h"
    save, back, forward = "<C-s>", "<C-o>", "<C-i>"
    variant = rng.choice(EDIT_SELECTION_VARIANTS)
    saved = ("l", save, "%", "stag[0-9]+<ret>", *variant, save, ";", "l")
    if scenario == 0:
        actions = (*saved, split, "2" + back, forward, focus_source, "2" + back, forward)
    elif scenario == 1:
        actions = (*saved, back, split, back, forward, focus_source, forward)
    elif scenario == 2:
        insert = rng.choice(("界", "é", "é", "👩‍💻"))
        actions = ("j", save, "j", "w", "<A-;>", save, "2k", f"i{insert}<esc>;", split, back, back, forward)
    else:
        actions = (*saved, split, focus_source, "<C-w>q", back, forward)
    return Case(text, actions, jumplist=True)


def jumplist_motion_case(rng, index):
    layout, scenario = divmod(index, 4)
    eol = "\r\n" if layout % 2 else "\n"
    prefixes = ("\t界é", "👩‍💻a", "aé", "界", "")
    rows = [f"{rng.choice(prefixes)} tag{row} {rng.choice(FRAGMENTS)}" for row in range(5)]
    text = eol.join(rows) + (eol if layout // 2 % 2 else "")
    back, forward = "<C-o>", "<C-i>"
    target = f"{rng.choice((2, 3, 4, 20))}g|"
    if scenario == 0:
        actions = ("l", "ge", "gg", f"{rng.randint(2, 4)}G", back, back, forward)
    elif scenario == 1:
        actions = ("j", target, target, back, forward)
    elif scenario == 2:
        actions = ("%", "stag[0-9]+<ret>", *rng.choice(EDIT_SELECTION_VARIANTS), target, back, forward)
    else:
        actions = ("l", "v", "l", target)
    return Case(text, actions, jumplist=True)


def buffer_navigation_case(rng, index):
    replacement = rng.choice(("界", "é", "∀", "薄"))
    other_replacement = rng.choice(("Ω", "λ", "中"))
    text = "alpha source" + rng.choice(("", "\n", "\r\n"))
    horizontal = index // 5 % 2 == 0
    split = "<C-w>s" if horizontal else "<C-w>v"
    focus_source = "<C-w>k" if horizontal else "<C-w>h"
    first_edit = f"r{replacement}"
    open_second, open_third = (f":e {name}<ret>" for name in BUFFER_NAVIGATION_TARGETS)
    variant = index % 5
    if variant == 0:
        # The source and clone both start on the second buffer. Editing
        # and leaving the third should update only the clone's history.
        actions = (first_edit, open_second, split, open_third, f"r{other_replacement}", open_second, focus_source, "gm")
    elif variant == 1:
        # One shared edit is consumed when the clone leaves the first
        # document. Leaving it in the source view should not consume it again.
        actions = (open_second, "ga", first_edit, split, "ga", "gm", focus_source, "ga", "gm")
    elif variant == 2:
        actions = (first_edit, open_second, split, "gm", focus_source, "gm")
    elif variant == 3:
        actions = (first_edit, open_second, "ga", "ga", "gm")
    else:
        # Rearm observation of the first file after its edit is consumed.
        # Its next edit should promote it after two newer files replaced it.
        actions = (
            first_edit, open_second, "rX", open_third, "rY",
            ":e fixture.txt<ret>", f"r{other_replacement}", open_second, "gm",
        )
    return Case(text, actions, jumplist=True)


def file_target_case(rng, index):
    variant, target_index = divmod(index, len(FILE_TARGETS))
    target = FILE_TARGETS[target_index]
    eol = rng.choice(("\n", "\r\n"))
    if target == "space name.txt" or variant % 4 == 3:
        text = f" \t {target}  " + rng.choice(("", eol))
        return Case(text, ("%", "gf"), file_target=target)
    if variant % 4 == 2:
        first, second = FILE_TARGETS[:2]
        pattern = "notes[.]txt|docs/subdir/topic[.]txt"
        text = first + eol + second + eol
        return Case(text, ("%", f"s{pattern}<ret>", ")", "<A-;>", "gf"), file_target=second)

    opening, closing = rng.choice((('"', '"'), ("(", ")"), ("[", "]")))
    prefix = rng.choice(("", "see ", "∀ 👩‍💻 ", "x " * 1100, "界 " * 750)) + opening
    relative = rng.choice(("", "./")) + target
    text = ("start" + eol if rng.choice((True, False)) else "") + prefix
    cursor = rng.choice((-1, len(relative))) if variant % 4 == 1 else rng.randrange(len(relative))
    cursor_byte = len((text + relative[:max(cursor, 0)]).encode("utf-8")) + min(cursor, 0)
    text += relative + closing + " later" + rng.choice(("", eol))
    return Case(text, ("gf",), cursor_byte=cursor_byte, file_target=target)


def change_case(rng, index):
    layout, scenario = divmod(index, 16)

    def rows(label, count):
        return [f"{label}-{row} {rng.choice(FRAGMENTS)}" for row in range(count)]

    context = [
        [f"context-{group} MARK", *rows(f"context-{group}", rng.randint(2, 5))]
        for group in range(5)
    ]
    top = rows("removed-at-start", rng.randint(0, 3) if layout % 4 >= 2 else 0)
    bottom = rows("removed-at-end", rng.randint(1, 3) if layout % 3 == 0 else 0)
    first_old, first_new = rows("before", rng.randint(1, 4)), rows("after", rng.randint(1, 4))
    removed = rows("removed", rng.randint(1, 3))
    added = rows("added", rng.randint(1, 3))
    original = [
        *top, *context[0], *first_old, *context[1], *context[2],
        *removed, *context[3], *rows("last-old", 1), *context[4], *bottom,
    ]
    current = [
        *context[0], *first_new, *context[1], *added, *context[2],
        *context[3], *rows("last-new", 1), *context[4],
    ]
    eol = "\r\n" if layout % 2 else "\n"
    git_base = eol.join(original) + eol
    text = eol.join(current) + (eol if layout // 2 % 3 else "")
    first_change = len(context[0]) + 1
    deletion = first_change + len(first_new) + len(context[1]) + len(added) + len(context[2])
    actions = (
        ("]g",), ("2]g",), ("99]g",), ("[G",), ("]G",),
        ("99gg", "2[g"), ("99gg", "99[g"), ("]g", "2<A-.>"),
        ("2]g", "<A-gt>"), ("v", "2]g"),
        ("%", "sMARK<ret>", ")", "2]g"), ("%", "sMARK<ret>", ")", "]G"),
        (f"{first_change}gg", "mag", "mag"),
        (f"{first_change}gg", "<A-;>", "mig"),
        (f"{deletion}gg", "mig"),
        ("%", "safter-|added-|last-new<ret>", ")", "mag"),
    )[scenario]
    return Case(text, actions, git_base=git_base)


def syntax_textobject_case(rng, index):
    layout, scenario = divmod(index, 16)
    fenced = layout % 2
    eol = "\r\n" if layout // 2 % 2 else "\n"
    lines = []
    body_rows = []
    capture_sites = []
    for block in range(2 if fenced else 1):
        if fenced:
            lines.extend((f"Section {block}", "```lua"))
        for number in range(1, 9):
            marker = f"MARK{block}{number}" if number <= 4 else "value"
            header = f"local function fn{block}_{number}("
            site = None
            if scenario in (12, 13):
                site = (len(lines), len(header))
                lines.extend((header + "first,", "  second)"))
            else:
                lines.append(header + ")")
            body_rows.append(len(lines))
            if scenario in (14, 15):
                prefix = "  local options = { " if scenario == 14 else '  local options = { label = "'
                site = (len(lines), len(prefix))
                lines.append('  local options = { label = "界", mode = "normal" }')
            capture_sites.append(site)
            lines.extend((
                f'  local {marker} = "{rng.choice(FRAGMENTS)}"',
                f"  return {marker}",
                "end",
            ))
            lines.extend([""] * rng.randint(1, 3))
        if fenced:
            lines.extend(("```", "Spacer"))

    actions = (
        ("maf",), ("mif",), ("]f",), ("2]f",), ("[f",), ("2[f",),
        ("2]f", "2<A-.>"), ("]f", "<A-gt>"),
        ("%", "sMARK[0-9]+<ret>", ")", "]f"),
        ("%", "sMARK[0-9]+<ret>", ")", "maf"),
        ("%", "sMARK[0-9]+<ret>", ")", "mif"),
        ("v", "2]f"),
        ("maa",), ("mia",), ("mae",), ("mie",),
    )[scenario]
    target = (8 if fenced else 0) + (4 if scenario in (4, 5) else 0)
    row, col = capture_sites[target] or (body_rows[target], 2)
    cursor = len((eol.join(lines[:row]) + eol + lines[row][:col]).encode("utf-8"))
    text = eol.join(lines) + (eol if layout // 4 % 2 == 0 else "")
    return Case(text, actions, filename="fixture.md" if fenced else "fixture.lua", cursor_byte=cursor)


def generate_cases(rng, families, starts, options):
    files = [(path.name, path.read_bytes().decode("utf-8")) for path in options.file or ()]
    file_count = len(files or options.language or ()) or 1
    for index in range(options.cases):
        iteration, file_index = divmod(index, file_count)
        family = families[(iteration + file_index) % len(families)]
        if family == "multicursor":
            yield family, multicursor_case(rng, index)
            continue
        if family == "buffer-navigation":
            yield family, buffer_navigation_case(rng, index)
            continue
        if family == "registers":
            yield family, register_case(rng, index)
            continue
        if family == "selection-case":
            yield family, selection_case(rng, index)
            continue
        if family == "integers":
            yield family, integer_case(rng, index)
            continue
        if family == "replace":
            yield family, replace_case(rng, index)
            continue
        if family == "adjacent-replace":
            yield family, adjacent_replace_case(rng, index)
            continue
        if family == "multiline-replace":
            yield family, multiline_replace_case(rng, index)
            continue
        if family == "file-targets":
            yield family, file_target_case(rng, index)
            continue
        if family == "changes":
            yield family, change_case(rng, index)
            continue
        if family == "syntax-textobjects":
            yield family, syntax_textobject_case(rng, index)
            continue
        if family == "comments":
            yield family, comments_case(rng, index)
            continue
        if family == "injected-comments":
            yield family, injected_comments_case(rng, index)
            continue
        if family == "nul-lines":
            yield family, nul_lines_case(rng, index)
            continue
        if family == "nul-regex":
            yield family, nul_regex_case(rng, index)
            continue
        if family == "word-spans":
            yield family, word_spans_case(rng, index)
            continue
        if family == "word-objects":
            yield family, word_object_case(rng, index)
            continue
        if family == "horizontal":
            yield family, horizontal_case(rng, index)
            continue
        if family == "display-columns":
            yield family, display_columns_case(rng, index)
            continue
        if family == "layout":
            yield family, layout_case(rng, index)
            continue
        if family == "alignment":
            yield family, alignment_case(rng, index)
            continue
        if family == "joins":
            yield family, join_case(rng, index)
            continue
        if family == "rotations":
            yield family, rotation_case(rng, index)
            continue
        if family == "adjacent-rotations":
            yield family, adjacent_rotation_case(rng, index)
            continue
        if family == "primary-rotations":
            yield family, primary_rotation_case(rng, index)
            continue
        if family == "counted-history":
            yield family, counted_history_case(rng, index)
            continue
        if family == "selection-commands":
            yield family, selection_commands_case(rng, index)
            continue
        if family == "line-inserts":
            yield family, line_insert_case(rng, index)
            continue
        if family == "line-paste-eof":
            yield family, line_paste_eof_case(rng, index)
            continue
        if family == "line-breaks":
            yield family, line_break_case(rng, index)
            continue
        if family == "trim":
            yield family, trim_case(rng, index)
            continue
        if family == "unicode-trim":
            yield family, unicode_trim_case(rng, index)
            continue
        if family == "indentation":
            yield family, indentation_case(rng, index)
            continue
        if family == "paragraphs":
            yield family, paragraph_case(rng, index)
            continue
        if family == "clone":
            yield family, clone_case(rng, index)
            continue
        if family == "split-lines":
            yield family, split_lines_case(rng, index)
            continue
        if family == "regex-selections":
            yield family, regex_selection_case(rng, index)
            continue
        if family == "linewise":
            yield family, linewise_case(rng, index)
            continue
        if family == "indent-blank":
            yield family, indent_blank_case(rng, index)
            continue
        if family == "line-boundary-insert":
            yield family, line_boundary_insert_case(rng, index)
            continue
        if family == "search":
            yield family, search_case(rng, index)
            continue
        if family == "motion-repeat":
            yield family, motion_repeat_case(rng, index)
            continue
        if family == "character-find":
            yield family, character_find_case(rng, index)
            continue
        if family == "jumplist":
            yield family, jumplist_case(rng, index)
            continue
        if family == "jumplist-replacement":
            yield family, jumplist_replacement_case(rng, index)
            continue
        if family == "jumplist-mode":
            yield family, jumplist_mode_case(rng, index)
            continue
        if family == "jumplist-splits":
            yield family, jumplist_split_case(rng, index)
            continue
        if family == "jumplist-motions":
            yield family, jumplist_motion_case(rng, index)
            continue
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
        elif family == "regex":
            filename, text = None, regex_fixture(rng)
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
        action in EDIT_REPLACEMENTS or action in LINE_COMMENT_KEYS or action.lstrip("0123456789") in EDIT_ROTATIONS
        or action.lstrip("0123456789").startswith(("mdm", "mrm")) or action in LAYOUT_KEYS
        or action.lstrip("0123456789") in (*LINE_INSERT_KEYS, "<gt>", "<lt>")
        or action in CASE_KEYS
        or action.lstrip("0123456789") in INTEGER_KEYS
        or action.lstrip("0123456789") in (*REPLACE_KEYS, *COMBINING_REPLACE_KEYS)
        or (action.startswith(("I", "A")) and action.endswith("<esc>"))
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
    return (
        keys.replace("<ret>", "<CR>")
        .replace("<A-:>", "<M-S-;>")
        .replace("<A-gt>", "<M-S-.>")
        .replace("<gt>", ">")
        .replace("<A-minus>", "<M-->")
        .replace("<A-", "<M-")
    )


def run_editors(case, options, directory):
    text, setup = starting_fixture(case)
    workspace = directory / "workspace"
    workspace.mkdir(exist_ok=True)
    fixture = workspace / (case.filename or "fixture.txt")
    if case.git_base is not None and not (workspace / ".git").exists():
        fixture.write_bytes(case.git_base.encode("utf-8"))
        git = ("git", "-c", "core.hooksPath=/dev/null", "-c", "core.autocrlf=false")
        for command in (
            ("init", "-q", "--template="),
            ("add", "-f", "--", fixture.name),
            ("-c", "user.name=Replay fixture", "-c", "user.email=replay@example.invalid",
             "-c", "commit.gpgsign=false", "commit", "-qm", "Replay baseline"),
        ):
            subprocess.run((*git, *command), cwd=workspace, check=True, capture_output=True, timeout=10)
    fixture.write_bytes(text.encode("utf-8"))
    if case.indent_size is not None:
        (workspace / ".editorconfig").write_text(
            f"root = true\n[*]\nindent_style = space\nindent_size = {case.indent_size}\n",
            encoding="utf-8",
        )
    if case.jumplist:
        (workspace / JUMPLIST_TARGET).write_bytes("destination €\nsecond 薄\n".encode())
        for name in BUFFER_NAVIGATION_TARGETS:
            (workspace / name).write_bytes(f"{name} Ω\nother 薄\n".encode())
    if case.file_target:
        for name in FILE_TARGETS:
            path = workspace / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(f"opened {name}\n".encode("utf-8"))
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
    batches = "".join(case.actions).split(INPUT_BATCH_BREAK)
    keys = "".join(batches)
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
            nvim_notation(setup), nvim_notation(batches[0]), case.start,
            "" if case.cursor_byte is None else str(case.cursor_byte),
            "lsp" if case.lsp else "",
            "source" if case.filename else "",
            "logical-lines" if case.logical_lines else "",
            "multicursor" if case.multicursor else "",
            "git" if case.git_base is not None else "",
            json.dumps([nvim_notation(batch) for batch in batches[1:]]) if len(batches) > 1 else "",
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
    if case.multicursor:
        return compare_multicursor(case, options, directory)
    if case.jumplist:
        return compare_jumplist(case, options, directory)
    if case.file_target:
        helix, neovim = run_editors(case, options, directory)
        mismatch = state_differences(helix, neovim)
        for name, state in (("Helix", helix), ("Neovim", neovim)):
            if state["text"] != f"opened {case.file_target}\n":
                mismatch.append(f"{name} should open {case.file_target}")
        return tuple(mismatch), helix, neovim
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
    rotation = operation.lstrip("0123456789")
    rotated_primary = None
    if rotation in EDIT_ROTATIONS:
        contents = [match[0] for match in matches]
        count = min(int(operation.removesuffix(rotation) or "1"), len(contents))
        shift = -count if rotation == "<A-)>" else count
        rotated_primary = (primary - shift) % len(contents)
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
        if rotated_primary is not None:
            mismatches = state_differences(*current)
            undone = checkpoint in ("first undo", "second undo")
            if undone and "primary_index" in mismatches:
                # Helix sets the rotated primary before editing. The wrapper
                # restores the primary captured at the start of the command.
                mismatches.remove("primary_index")
            expected_primaries = (rotated_primary, primary if undone else rotated_primary)
            if tuple(state["primary_index"] for state in current) != expected_primaries:
                mismatches.append("unexpected primary index")
            if mismatches:
                return tuple(f"after {checkpoint}: {field}" for field in mismatches), *current
    return (), *current


def compare_multicursor(case, options, directory):
    setup_end = len(case.actions) - 4
    setup = run_editors(replace(case, actions=case.actions[:setup_end]), options, directory)
    mismatch = state_differences(*setup)
    if mismatch:
        return tuple(f"setup {field}" for field in mismatch), *setup
    if len(setup[0]["ranges"]) < 2 or setup[0]["text"] != case.text:
        return ("setup should select multiple targets without editing the buffer",), *setup

    operation = case.actions[setup_end]
    # The adapters differ in where they leave the caret after opening a line
    # or moving the caret in Insert mode. Compare their undo positions and
    # verify that each editor's redo restores its own post-edit positions.
    compare_positions = operation[0] not in "oO" and "<left>" not in operation
    for end, checkpoint in enumerate(("edit", "undo", "redo", "second undo"), setup_end + 1):
        current = run_editors(replace(case, actions=case.actions[:end]), options, directory)
        left, right = current
        mismatch = state_differences(left, right)
        if not compare_positions and checkpoint in ("edit", "redo"):
            mismatch = [field for field in mismatch if field not in ("anchor", "head", "cursor")]
        if not right["native_cascade_edits"] or right["native_cursors_remaining"]:
            mismatch.append("Neovim should replay and clear its native cursors")
        if checkpoint == "edit":
            edited = current
            if left["text"] == case.text:
                mismatch.append("the edit should change the buffer")
        elif checkpoint == "redo":
            if any(state_differences(expected, state) for expected, state in zip(edited, current)):
                mismatch.append("redo should restore the edit and its selections")
        elif left["text"] != case.text or right["text"] != case.text:
            mismatch.append("undo should restore the original bytes")
        elif checkpoint == "undo":
            undone = current
        elif any(state_differences(expected, state) for expected, state in zip(undone, current)):
            mismatch.append("second undo should restore the first undo's selections")
        if mismatch:
            return tuple(f"after {checkpoint}: {field}" for field in mismatch), *current
    return (), *current


def compare_jumplist(case, options, directory):
    # Snapshot API returns just the final state, so replay each prefix to
    # catch a wrong destination even if later navigation happens to converge.
    for end in range(1, len(case.actions) + 1):
        current = run_editors(replace(case, actions=case.actions[:end]), options, directory)
        mismatch = state_differences(*current)
        if mismatch:
            action = case.actions[end - 1]
            return tuple(f"step {end}, {action}: {field}" for field in mismatch), *current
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
    if case.file_target is not None and (
        case.file_target not in FILE_TARGETS or case.start != "fresh" or case.actions[-1:] != ("gf",)
    ):
        raise ValueError("File target replays require a generated target and must end in gf")
    if case.filename is not None and (
        not isinstance(case.filename, str)
        or case.filename in ("", ".", "..")
        or Path(case.filename).name != case.filename
    ):
        raise ValueError("Replay filename must be a single filename")
    if case.lsp and not case.filename:
        raise ValueError("--lsp requires a source filename")
    if case.git_base is not None and (not isinstance(case.git_base, str) or case.start != "fresh"):
        raise ValueError("Git replays require baseline text and a fresh start")
    if type(case.multicursor) is not bool or (case.multicursor and (
        case.start != "fresh" or case.actions[:2] != ("%", f"s{EDIT_TARGET}<ret>")
        or case.actions[2:-4] not in EDIT_SELECTION_VARIANTS or case.actions[-3:] != UNDO_ROUNDTRIP
        or case.actions[-4] not in MULTICURSOR_INSERTS
    )):
        raise ValueError("Multicursor replays require regex selection, a generated insert, and u, U, u")
    if type(case.jumplist) is not bool or (case.jumplist and (
        not case.actions or case.start != "fresh" or case.filename or case.cursor_byte is not None
    )):
        raise ValueError("Jumplist replays require a generated fixture and actions from a fresh start")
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
            or (case.actions[-4] not in EDIT_REPLACEMENTS
                and case.actions[-4].lstrip("0123456789") not in EDIT_ROTATIONS)
            or case.actions[-3:] != UNDO_ROUNDTRIP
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
    parser.add_argument(
        "--family",
        choices=(*MOTIONS, "regex", "search", "motion-repeat", "character-find", "multicursor", "selection-case", "jumplist", "buffer-navigation", "comments", "layout", "rotations", "line-inserts", "trim",
                 "unicode-trim", "indentation", "adjacent-rotations", "primary-rotations", "counted-history", "paragraphs", "clone", "split-lines", "joins", "alignment", "line-breaks", "line-paste-eof",
                 "regex-selections", "linewise", "indent-blank",
                 "line-boundary-insert", "endpoints", "history", "edits",
                 "macros", "registers", "syntax-history", "syntax-textobjects", "file-targets", "changes",
                 "replace", "adjacent-replace", "multiline-replace", "selection-commands", "integers", "jumplist-splits", "jumplist-motions", "jumplist-mode", "jumplist-replacement",
                 "injected-comments", "nul-lines", "nul-regex", "word-spans", "word-objects", "horizontal", "display-columns"),
    )
    parser.add_argument("--start", choices=(*STARTS, "all"), default="fresh")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--file", action="append", type=Path, help="sample a UTF-8 source file, repeatable")
    source.add_argument("--corpus", action="append", type=Path, help="sample tracked source files under a Git directory, repeatable")
    parser.add_argument("--language", action="append", choices=sorted(set(LANGUAGES.values())),
                        help="generate fixtures or filter corpus languages, repeatable")
    parser.add_argument("--lsp", action="store_true", help="require an initialized language server in both editors")
    parser.add_argument("--logical-lines", action="store_true", help="compare with wrapping disabled in both editors")
    parser.add_argument("--keep-going", action="store_true", help="continue after reporting each mismatch")
    parser.add_argument("--no-minimize", action="store_true", help="report the generated fixture without reducing it")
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
    if options.family == "multicursor" and not options.replay and (options.start != "fresh" or has_source):
        parser.error("--family multicursor generates its own fixture and starts with regex selection")
    if options.family in ("jumplist", "jumplist-replacement", "jumplist-mode", "jumplist-splits", "jumplist-motions", "buffer-navigation") and not options.replay and (options.start != "fresh" or has_source):
        parser.error(f"--family {options.family} generates its own fixture and starts fresh")
    if options.family in (
        "comments", "injected-comments", "nul-lines", "nul-regex", "word-spans", "word-objects", "horizontal", "display-columns",
    ) and not options.replay and (options.start != "fresh" or has_source):
        parser.error(f"--family {options.family} generates its own fixtures and starts fresh")
    if options.family in (
        "layout", "alignment", "joins", "rotations", "adjacent-rotations", "primary-rotations", "counted-history", "line-inserts", "line-breaks", "line-paste-eof", "trim", "unicode-trim", "indentation",
        "paragraphs", "clone", "split-lines",
        "regex-selections", "linewise", "indent-blank",
        "line-boundary-insert", "selection-case", "file-targets", "replace", "adjacent-replace", "multiline-replace",
        "selection-commands", "integers",
    ) and not options.replay and (
        options.start != "fresh" or has_source
    ):
        parser.error(f"--family {options.family} generates its own fixtures and starts fresh")
    if options.family in ("search", "motion-repeat", "character-find", "changes", "syntax-textobjects", "registers") and not options.replay and (
        options.start != "fresh" or has_source
    ):
        parser.error(f"--family {options.family} generates its own fixtures and starts fresh")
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
            multicursor=saved.get("multicursor", False),
            jumplist=saved.get("jumplist", False),
            indent_size=saved.get("indent_size"),
            file_target=saved.get("file_target"),
            git_base=saved.get("git_base"),
        )
        cases = iter((("replay", case),))
        options.logical_lines = case.logical_lines
    if options.logical_lines or options.family == "display-columns":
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
                print(f"Seed {options.seed}, case {index}, family {family}, start {case.start}", flush=True)
                if endpoint == "closing" and not opening_failed:
                    print(f"Case {index - 1}, opening delimiter passed")
            if (not options.replay and not options.no_minimize and case.delimiter_bytes is None and not case.history
                and case.edit_pattern is None and case.control_actions is None and not case.syntax_history
                and not case.multicursor and not case.jumplist):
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
