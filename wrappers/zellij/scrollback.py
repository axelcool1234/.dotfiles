import json
import os
import subprocess
import sys
from pathlib import Path


def edit_scrollback(zellij, nu_config):
    session = os.environ.get("ZELLIJ_SESSION_NAME")
    origin = os.environ.get("ZELLIJ_ORIGIN_PANE_ID", "")
    prefix, _, pane_id = origin.partition("_")
    if not session or prefix != "terminal" or not pane_id.isdecimal():
        return

    action = [zellij, "--session", session, "action"]
    try:
        result = subprocess.run(
            [*action, "list-panes", "--all", "--json"],
            capture_output=True, text=True, check=True,
        )
        pane = next(
            (pane for pane in json.loads(result.stdout)
             if pane["id"] == int(pane_id) and not pane["is_plugin"]),
            {},
        )
    except (subprocess.CalledProcessError, ValueError):
        pane = {}

    # OSC 133 distinguishes an editable prompt from output even when
    # Nushell itself is running a builtin. Check the config argument as well
    # so the private key event only goes to Nushell with our matching binding.
    command = (pane.get("pane_command") or "").split()
    if (
        pane.get("command_state", {}).get("phase") in ("AtPrompt", "Typing")
        and command and Path(command[0]).name == "nu"
        and f"--config={nu_config}" in command[1:]
    ):
        forwarded = subprocess.run(
            [*action, "send-keys", "--pane-id", origin, "Ctrl Alt Shift F12"]
        )
        if forwarded.returncode == 0:
            return

    subprocess.run([*action, "edit-scrollback", "--ansi", "--pane-id", origin], check=True)


if __name__ == "__main__":
    edit_scrollback(*sys.argv[1:])
