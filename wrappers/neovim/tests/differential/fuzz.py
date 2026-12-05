#!/usr/bin/env python3
"""Compare generated motion sequences against the Helix integration binary."""

import argparse
from dataclasses import asdict, dataclass, replace
import json
from pathlib import Path
import random
import shutil
from string import ascii_letters
import subprocess
import sys
import tempfile


MOTIONS = {
    "word": ("w", "e", "b", "W", "E", "B"),
    "find": ("f", "t", "F", "T"),
    "lines": ("x", "X", "j", "k", "C"),
    "vertical": ("h", "j", "k", "l"),
}
SELECTION_ACTIONS = ("v", "<A-;>", ";")
FRAGMENTS = ("alpha", "b", "a_b", "éclair", "é", "∀", "パー", "👩‍💻", "...")
SEPARATORS = (" ", "  ", "\t", ".!", "-", "")
STARTS = ("fresh", "typed", "multi")


@dataclass(frozen=True)
class Case:
    text: str
    actions: tuple[str, ...]
    start: str = "fresh"
    primary_index: int = 0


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


def generate(rng, family, starts):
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
    actions = []
    for _ in range(rng.randint(1, 5)):
        if rng.randrange(4) == 0:
            actions.append(rng.choice(SELECTION_ACTIONS))
        key = rng.choice(MOTIONS[family])
        count = rng.choice(("", "", "", "2", "3", "9", "99"))
        if family == "find":
            present = tuple(char for char in "ab_é∀.!" if char in text)
            key += rng.choice(present + ("z", "<ret>"))
        actions.append(count + key)
    if rng.randrange(6) == 0:
        actions.append("d")
    return Case(text, tuple(actions))


def generate_cases(rng, families, starts, count):
    for index in range(count):
        family = families[index % len(families)]
        case = generate(rng, family, starts)
        for start in starts:
            primary = rng.randrange(2) if start == "multi" else 0
            yield family, replace(case, start=start, primary_index=primary)


def executable(path):
    found = shutil.which(str(Path(path).expanduser()))
    if not found:
        raise ValueError(f"Executable unavailable: {path}")
    return str(Path(found).resolve())


def snapshot(command, directory):
    run = subprocess.run(command, cwd=directory, capture_output=True, encoding="utf-8", timeout=10)
    if run.returncode:
        raise ValueError(f"{command[0]} exited with {run.returncode}\n{run.stderr}{run.stdout}")
    try:
        return json.loads(run.stdout)
    except json.JSONDecodeError as error:
        raise ValueError(f"{command[0]} returned invalid snapshot JSON\n{run.stdout}{run.stderr}") from error


def differences(case, helix, neovim):
    fields = [field for field in ("text", "mode", "primary_index") if helix[field] != neovim[field]]
    left, right = helix["ranges"], neovim["ranges"]
    if len(left) != len(right):
        fields.append("range count")
    else:
        for field in ("anchor", "head", "cursor"):
            if any(a[field] != b[field] for a, b in zip(left, right)):
                fields.append(field)
    if "d" not in case.actions:
        for name, state in (("Helix", helix), ("Neovim", neovim)):
            if state["text"] != case.text:
                fields.append(f"{name} changed text during a motion")
    return tuple(fields)


def nvim_notation(keys):
    return keys.replace("<ret>", "<CR>").replace("<A-;>", "<M-;>")


def run_editors(case, options, directory):
    text, setup = starting_fixture(case)
    fixture = directory / "fixture.txt"
    fixture.write_bytes(text.encode("utf-8"))
    keys = "".join(case.actions)
    helix = snapshot(
        [
            options.helix,
            "--config", options.helix_config,
            "--log", str(directory / "helix.log"),
            "--keys", setup + keys,
            str(fixture),
        ],
        directory,
    )
    neovim = snapshot(
        [
            options.nvim, "--headless", "-n", "-i", "NONE",
            str(fixture), "-l", str(Path(__file__).with_name("snapshot.lua").resolve()),
            nvim_notation(setup), nvim_notation(keys), case.start,
        ],
        directory,
    )
    return helix, neovim


def compare(case, options, directory):
    if case.start != "fresh":
        # Verify the shared starting selection before judging the tested keys.
        setup = replace(case, actions=())
        helix, neovim = run_editors(setup, options, directory)
        mismatch = differences(setup, helix, neovim)
        if mismatch:
            return tuple(f"setup {field}" for field in mismatch), helix, neovim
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
    lines = tuple(case.text.splitlines(keepends=True))
    lines = prune(lines, lambda parts: fails(replace(case, text="".join(parts))))
    case = replace(case, text="".join(lines))
    case = replace(case, text=prune(case.text, lambda text: fails(replace(case, text=text))))
    case = replace(case, actions=prune(case.actions, lambda actions: fails(replace(case, actions=actions))))
    return shrink_counts(case, fails)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helix", default="~/Projects/helix/target/debug/hx")
    parser.add_argument("--helix-config", type=Path, required=True)
    parser.add_argument("--nvim", default="nvim")
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--cases", type=int, default=32)
    parser.add_argument("--family", choices=MOTIONS)
    parser.add_argument("--start", choices=(*STARTS, "all"), default="fresh")
    parser.add_argument("--replay", type=Path, help="JSON object with text and actions from a previous failure")
    options = parser.parse_args()
    if options.cases < 1:
        parser.error("--cases must be positive")
    options.helix = executable(options.helix)
    options.nvim = executable(options.nvim)
    options.helix_config = str(options.helix_config.expanduser().resolve(strict=True))

    rng = random.Random(options.seed)
    families = (options.family,) if options.family else tuple(MOTIONS)
    starts = STARTS if options.start == "all" else (options.start,)
    cases = generate_cases(rng, families, starts, options.cases)
    if options.replay:
        saved = json.loads(options.replay.read_text(encoding="utf-8"))
        if (
            not isinstance(saved, dict)
            or not isinstance(saved.get("text"), str)
            or not isinstance(saved.get("actions"), list)
            or not all(isinstance(action, str) and action for action in saved["actions"])
        ):
            raise ValueError("Replay JSON requires a text string and an array of key actions")
        case = Case(
            saved["text"], tuple(saved["actions"]), saved.get("start", "fresh"),
            saved.get("primary_index", 0),
        )
        if starting_fixture(case) is None or case.primary_index not in (0, 1):
            raise ValueError("Replay fixture cannot produce the requested starting state")
        cases = iter((("replay", case),))

    with tempfile.TemporaryDirectory(prefix="helix-replay-") as path:
        directory = Path(path)
        for index, (family, case) in enumerate(cases, 1):
            mismatch, helix, neovim = compare(case, options, directory)
            if not mismatch:
                continue
            if not options.replay:
                print(f"Seed {options.seed}, case {index}, family {family}, start {case.start}")
                print("Generated:", json.dumps(asdict(case), ensure_ascii=False))

                def retains_mismatch(candidate):
                    return starting_fixture(candidate) is not None and compare(candidate, options, directory)[0] == mismatch

                minimal = minimize(case, retains_mismatch)
                replayed, left, right = compare(minimal, options, directory)
                if replayed == mismatch:
                    case, helix, neovim = minimal, left, right
            print("Replay:", json.dumps(asdict(case), ensure_ascii=False))
            print("Differences:", ", ".join(mismatch))
            print("Helix:", json.dumps(helix, ensure_ascii=False))
            print("Neovim:", json.dumps(neovim, ensure_ascii=False))
            return 1

    if options.replay:
        print("Replay matched")
    else:
        print(f"All {options.cases * len(starts)} cases matched (seed {options.seed})")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(error, file=sys.stderr)
        sys.exit(2)
