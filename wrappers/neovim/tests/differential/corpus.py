"""Seeded sampling of tracked source files and their Tree-sitter landmarks."""

from collections import defaultdict
from pathlib import Path
import subprocess
import tempfile

from sources import SOURCES


LANGUAGES = {
    **{Path(filename).suffix: language for language, (filename, _) in SOURCES.items()},
    ".cc": "cpp",
    ".cxx": "cpp",
    ".bash": "bash",
    ".cjs": "javascript",
    ".htm": "html",
    ".jsx": "javascript",
    ".mjs": "javascript",
    ".md": "markdown",
    ".yml": "yaml",
}
DEFAULT_LSP_LANGUAGES = {"c", "cpp", "javascript", "lean", "lua", "nix", "python", "rust", "tsx", "typescript", "typst"}
MAX_BYTES = 64 * 1024


def tracked_sources(roots, languages, lsp):
    eligible_languages = set(languages or (DEFAULT_LSP_LANGUAGES if lsp else LANGUAGES.values()))
    groups = defaultdict(set)
    for root in roots:
        root = root.expanduser().resolve(strict=True)
        result = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z", "--", "."],
            capture_output=True, timeout=10,
        )
        if result.returncode:
            raise ValueError(f"Cannot list tracked files under {root}: {result.stderr.decode().strip()}")
        for name in result.stdout.decode("utf-8", errors="surrogateescape").split("\0"):
            path = root / name
            language = LANGUAGES.get(path.suffix)
            if language not in eligible_languages:
                continue
            if not path.is_symlink() and path.is_file() and 0 < path.stat().st_size <= MAX_BYTES:
                groups[language].add(path)

    if not groups:
        raise ValueError("No eligible tracked source files in the corpus")
    return {language: sorted(paths) for language, paths in sorted(groups.items())}


def syntax_landmarks(path, data, nvim, snapshot, edges=False):
    # Probe the same isolated filename and bytes that both editors will open.
    with tempfile.TemporaryDirectory(prefix="helix-syntax-") as directory:
        root = Path(directory)
        fixture = root / path.name
        fixture.write_bytes(data)
        script = Path(__file__).with_name("syntax.lua").resolve()
        command = [nvim, "--headless", "-n", "-i", "NONE", str(fixture), "-l", str(script)]
        if edges:
            command.append("edges")
        result = snapshot(command, root)

    # Injection traversal order can vary between editor processes.
    sites = {name: sorted(set(offsets)) for name, offsets in sorted(result["sites"].items())}
    pairs = defaultdict(list)
    for kind, bounds in sorted({(pair["kind"], tuple(pair["bytes"])) for pair in result["pairs"]}):
        pairs[kind].append(bounds)
    return sites, dict(pairs)


def select_site(rng, sites, visits):
    if not sites:
        return None, None
    # Prioritize under-sampled kinds, then choose an occurrence by seed.
    fewest = min(visits.get(kind, 0) for kind in sites)
    kind = rng.choice([kind for kind in sites if visits.get(kind, 0) == fewest])
    visits[kind] = fewest + 1
    return rng.choice(sites[kind]), kind
