"""Measure startup, Insert mode, and regex selection across Neovim builds."""

import argparse
import math
import os
from pathlib import Path
import select
import shutil
import statistics
import subprocess
import tempfile
import time
from contextlib import contextmanager
from dataclasses import dataclass

import msgpack


@dataclass(frozen=True)
class Build:
    label: str
    mode: str
    executable: str
    cache: Path


class Editor:
    def __init__(self, process):
        self.process = process
        self.responses = msgpack.Unpacker(raw=False)
        self.request_id = 0

    def request(self, method, *args):
        self.request_id += 1
        self.process.stdin.write(msgpack.packb([0, self.request_id, method, args]))
        deadline = time.monotonic() + 10
        while True:
            for message in self.responses:
                if message[0] == 1:
                    if message[1] != self.request_id or message[2] is not None:
                        raise RuntimeError(f"{method} failed: {message}")
                    return message[3]
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
                raise TimeoutError(method)
            data = os.read(self.process.stdout.fileno(), 65536)
            if not data:
                raise RuntimeError(f"Neovim exited while handling {method}")
            self.responses.feed(data)

    def lua(self, code, *args):
        return self.request("nvim_exec_lua", code, args)

    def await_state(self, code, *args):
        deadline = time.monotonic() + 10
        while not self.lua(code, *args):
            if time.monotonic() > deadline:
                raise TimeoutError(code)


@contextmanager
def open_editor(build, *files, cache=None):
    env = {**os.environ, "XDG_CACHE_HOME": str(cache or build.cache)}
    command = [build.executable, "--embed", "--headless", "-n", "-i", "NONE"]
    if build.mode == "stock":
        command.append("--clean")
    elif build.mode == "legacy":
        env["NVIM_HELIX_NATIVE_MULTICURSOR"] = "0"
    with tempfile.TemporaryFile() as errors:
        with subprocess.Popen(
            [*command, *files],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=errors,
            bufsize=0,
            env=env,
        ) as process:
            try:
                yield Editor(process)
            except Exception as error:
                errors.seek(0)
                diagnostic = errors.read().decode(errors="replace").strip()
                raise RuntimeError(f"{build.label}: {error}\n{diagnostic}".rstrip()) from error
            finally:
                if process.poll() is None:
                    process.kill()


def elapsed_ms(start):
    return (time.perf_counter_ns() - start) / 1_000_000


def startup(build, *files, cache=None):
    start = time.perf_counter_ns()
    with open_editor(build, *files, cache=cache) as editor:
        editor.await_state("return vim.v.vim_did_enter == 1")
        return elapsed_ms(start)


def insert_trial(build, count):
    stock = build.mode == "stock"
    with open_editor(build) as editor:
        editor.await_state("return vim.v.vim_did_enter == 1")
        editor.lua("""
            local count, stock = ...
            vim.opt.updatetime = 100000
            vim.bo.filetype = "text"
            marks = vim.api.nvim_create_namespace("nvim.multicursor")
            vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ "token" }, count))
            if stock then
              for row = 1, count - 1 do
                vim.api.nvim_buf_set_extmark(0, marks, row, 0, {})
              end
            else
              helix = require("axelcool1234.helix")
              if count > 1 then
                helix.select_whole_buffer()
                helix.select_regex_matches("token")
                assert(helix.current_selection():len() == count)
              end
            end
        """, count, stock)

        start = time.perf_counter_ns()
        editor.request("nvim_input", "i")
        editor.await_state('return vim.api.nvim_get_mode().mode == "i"')
        entry = elapsed_ms(start)
        expected_marks = 0 if build.mode == "legacy" else count - 1
        editor.lua("assert(#vim.api.nvim_buf_get_extmarks(0, marks, 0, -1, {}) == ...)", expected_marks)

        keys = []
        for index in range(1, 19):
            start = time.perf_counter_ns()
            editor.request("nvim_input", "x")
            editor.await_state("return vim.api.nvim_buf_get_lines(0, -2, -1, false)[1] == ...", "x" * index + "token")
            keys.append(elapsed_ms(start))

        start = time.perf_counter_ns()
        editor.request("nvim_input", "<Esc>")
        editor.await_state("""
            local count, stock = ...
            return vim.api.nvim_get_mode().mode == "n"
              and (stock or (#vim.api.nvim_buf_get_extmarks(0, marks, 0, -1, {}) == 0
                and helix.current_selection():len() == count))
        """, count, stock)
        escape = elapsed_ms(start)
        editor.lua("""
            local count, expected = ...
            local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
            assert(#lines == count)
            for _, line in ipairs(lines) do assert(line == expected, line) end
        """, count, "x" * 18 + "token")
        return keys[3:], entry, escape


def regex_trial(build, count):
    stock = build.mode == "stock"
    with open_editor(build) as editor:
        editor.await_state("return vim.v.vim_did_enter == 1")
        editor.lua("""
            local count, stock = ...
            local lines = {}
            for row = 1, count do
              lines[row] = "é 👩‍💻 tag" .. row .. " ∀"
            end
            vim.bo.filetype = "text"
            vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
            if not stock then
              helix = require("axelcool1234.helix")
              helix.select_whole_buffer()
            end
        """, count, stock)
        start = time.perf_counter_ns()
        if stock:
            editor.lua(r"""
                local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
                matches = vim.fn.matchstrlist({ text }, [[\vtag[0-9]+]])
            """)
        else:
            editor.lua('helix.select_regex_matches("tag[0-9]+")')
        elapsed = elapsed_ms(start)
        editor.lua("assert((matches and #matches or helix.current_selection():len()) == ...)", count)
        return elapsed


def interleave(builds, trials, measure):
    results = [[] for _ in builds]
    for turn in range(trials):
        for offset in range(len(builds)):
            index = (turn + offset) % len(builds)
            results[index].append(measure(builds[index]))
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--editor", nargs=3, metavar=("LABEL", "MODE", "NVIM"), action="append", required=True,
                        help="add an executable with mode stock, legacy, or native")
    parser.add_argument("--trials", type=int, default=7)
    parser.add_argument("--cursors", type=int, nargs="+", default=[1, 100, 500, 1000])
    parser.add_argument("--cold-startup", action="store_true", help="use a fresh cache for each startup sample")
    parser.add_argument("--regex-matches", type=int, nargs="+", help="measure regex selection with these match counts")
    args = parser.parse_args()
    if args.trials < 1 or min(args.regex_matches or args.cursors) < 1:
        parser.error("trial, match, and cursor counts must be positive")

    with tempfile.TemporaryDirectory(prefix="nvim-benchmark-") as directory:
        root = Path(directory)
        builds = []
        for index, (label, mode, command) in enumerate(args.editor):
            executable = shutil.which(os.path.expanduser(command))
            if mode not in {"stock", "legacy", "native"} or executable is None:
                parser.error(f"invalid mode or executable for {label}")
            builds.append(Build(label, mode, executable, root / str(index)))

        for build in builds:
            startup(build)

        if args.regex_matches:
            print("Matches | Build | Median regex selection (ms)", flush=True)
            for count in args.regex_matches:
                samples = interleave(builds, args.trials, lambda build: regex_trial(build, count))
                for build, results in zip(builds, samples):
                    print(f"{count:7} | {build.label:25} | {statistics.median(results):8.2f}", flush=True)
            return

        sample = root / "sample.txt"
        sample.write_text("sample text\n" * 100, encoding="utf-8")
        cache_mode = "cold" if args.cold_startup else "warm"
        for title, files in [("Empty startup", []), ("Text file startup", [sample])]:
            print(f"{title} ({cache_mode} cache), median ms to VimEnter", flush=True)

            def measure(build):
                if args.cold_startup:
                    with tempfile.TemporaryDirectory(dir=root) as cache:
                        return startup(build, *files, cache=cache)
                return startup(build, *files)

            for build, samples in zip(builds, interleave(builds, args.trials, measure)):
                print(f"{build.label:25} {statistics.median(samples):8.2f}", flush=True)

        print("Cursors | Build | Median key (ms) | p95 key (ms) | Median entry (ms) | Median Escape (ms)", flush=True)
        for count in args.cursors:
            samples = interleave(builds, args.trials, lambda build: insert_trial(build, count))
            for build, results in zip(builds, samples):
                keys = sorted(key for trial, _, _ in results for key in trial)
                tail = keys[math.ceil(0.95 * len(keys)) - 1]
                entry = statistics.median(entry for _, entry, _ in results)
                escape = statistics.median(escape for _, _, escape in results)
                print(f"{count:7} | {build.label:25} | {statistics.median(keys):6.2f} | {tail:6.2f} "
                      f"| {entry:6.2f} | {escape:6.2f}", flush=True)


if __name__ == "__main__":
    main()
