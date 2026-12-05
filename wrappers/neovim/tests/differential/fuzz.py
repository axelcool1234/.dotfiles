#!/usr/bin/env python3
"""Compare generated motion sequences against the Helix integration binary."""

import argparse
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

from sources import DELIMITED_EXAMPLES, SOURCES, synthesize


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
    ".lua": (".luarc.json", "{}\n"),
    ".ts": ("tsconfig.json", "{}\n"),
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


def generate_endpoints(case, language, index):
    examples = DELIMITED_EXAMPLES[language]
    opening, content, closing = examples[index % len(examples)]
    start = case.text.index(opening + content + closing)
    open_start = len(case.text[:start].encode("utf-8"))
    open_end = open_start + len(opening.encode("utf-8"))
    close_start = open_end + len(content.encode("utf-8"))
    close_end = close_start + len(closing.encode("utf-8"))
    key = MOTIONS["brackets"][index % len(MOTIONS["brackets"])]
    if key in ("mi", "ma"):
        key += PAIR_KEYS[opening[-1]]
    if key == "mrm":
        key += "{" if opening == "[" else "["
    for cursor in (open_start, close_start):
        yield replace(case, actions=(key,), cursor_byte=cursor,
                      delimiter_bytes=(open_start, open_end, close_start, close_end))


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
        elif family == "brackets":
            filename, text = None, "a({ [b] (c) }) '[(]' \"(x)\" $a + b$\nd(e[f{g}])\n"
        else:
            filename, text = None, generate_text(rng, starts)
        case = Case(text, (), filename=filename, lsp=options.lsp)
        if family == "endpoints":
            yield from ((family, endpoint) for endpoint in generate_endpoints(case, language, family_index))
            continue
        if family == "brackets":
            case = generate_brackets(rng, case, family_index, "fresh" in starts)
        else:
            if filename and "fresh" in starts:
                case = replace(case, cursor_byte=source_cursor(rng, text))
            case = generate(rng, family, case, family_index)
        for start in starts:
            primary = rng.randrange(2) if start == "multi" else 0
            cursor = case.cursor_byte if start == "fresh" else None
            yield family, replace(case, start=start, primary_index=primary, cursor_byte=cursor)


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


def differences(case, helix, neovim):
    fields = [field for field in ("text", "mode", "primary_index") if helix[field] != neovim[field]]
    left, right = helix["ranges"], neovim["ranges"]
    if len(left) != len(right):
        fields.append("range count")
    else:
        for field in ("anchor", "head", "cursor"):
            if any(a[field] != b[field] for a, b in zip(left, right)):
                fields.append(field)
    edits = any(
        action == "d" or action.lstrip("0123456789").startswith(("mdm", "mrm"))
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

    helix, neovim = run_editors(case, options, directory)
    return differences(case, helix, neovim), helix, neovim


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helix", default="~/Projects/helix/target/debug/hx")
    parser.add_argument("--helix-config", type=Path, required=True)
    parser.add_argument("--nvim", default="nvim")
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--cases", type=int, default=32)
    parser.add_argument("--family", choices=(*MOTIONS, "endpoints"))
    parser.add_argument("--start", choices=(*STARTS, "all"), default="fresh")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--language", action="append", choices=SOURCES, help="generate source fixtures, repeatable")
    source.add_argument("--file", action="append", type=Path, help="sample a UTF-8 source file, repeatable")
    parser.add_argument("--lsp", action="store_true", help="require an initialized language server in both editors")
    parser.add_argument("--keep-going", action="store_true", help="continue after reporting each mismatch")
    parser.add_argument("--replay", type=Path, help="JSON object with text and actions from a previous failure")
    options = parser.parse_args()
    if options.cases < 1:
        parser.error("--cases must be positive")
    if (options.language or options.file) and options.replay:
        parser.error("--file and --language cannot be combined with --replay")
    if options.family == "treesitter" and not (options.language or options.file or options.replay):
        parser.error("--family treesitter requires --file or --language")
    if options.family == "endpoints" and not options.replay and (
        not options.language or options.start != "fresh"
    ):
        parser.error("--family endpoints requires --language and a fresh start")
    if options.lsp and not (options.language or options.file or options.replay):
        parser.error("--lsp requires --file, --language, or --replay")
    options.helix = executable(options.helix)
    options.nvim = executable(options.nvim)
    options.helix_config = str(options.helix_config.expanduser().resolve(strict=True))

    rng = random.Random(options.seed)
    if options.family:
        families = (options.family,)
    else:
        families = tuple(
            family for family in MOTIONS if options.file or options.language or family != "treesitter"
        )
    starts = STARTS if options.start == "all" else (options.start,)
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
        case = Case(
            saved["text"], tuple(saved["actions"]), saved.get("start", "fresh"),
            saved.get("primary_index", 0), saved.get("filename"), saved.get("cursor_byte"),
            saved.get("lsp", False) or options.lsp, None if delimiters is None else tuple(delimiters),
        )
        cases = iter((("replay", case),))

    failures = 0
    contexts = set()
    opening_failed = False
    with tempfile.TemporaryDirectory(prefix="helix-replay-") as path:
        for index, (family, case) in enumerate(cases, 1):
            validate_case(case)
            directory = Path(path) / str(index)
            directory.mkdir()
            # Action-only reductions share the same independently verified setup.
            setup_cache = {}
            mismatch, helix, neovim = compare(case, options, directory, setup_cache)
            endpoint = case.endpoint()
            if endpoint == "opening":
                opening_failed = bool(mismatch)
            if case.filename:
                context = report_context(helix, neovim)
                if context not in contexts:
                    print(context, flush=True)
                    contexts.add(context)
            if not mismatch:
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
            if not options.replay and case.delimiter_bytes is None:
                print("Generated:", json.dumps(asdict(case), ensure_ascii=False))

                def retains_mismatch(candidate):
                    return starting_fixture(candidate) is not None and compare(
                        candidate, options, directory, setup_cache
                    )[0] == mismatch

                minimal = minimize(case, retains_mismatch)
                replayed, left, right = compare(minimal, options, directory, setup_cache)
                if replayed == mismatch:
                    case, helix, neovim = minimal, left, right
            print("Replay:", json.dumps(asdict(case), ensure_ascii=False))
            describe_cursor(case)
            print("Differences:", ", ".join(mismatch))
            print("Helix:", json.dumps(helix, ensure_ascii=False))
            print("Neovim:", json.dumps(neovim, ensure_ascii=False))
            if not options.keep_going and endpoint != "opening":
                break

    if failures:
        result = "failed endpoint checks" if case.delimiter_bytes else "differed"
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
