#!/usr/bin/env python3
"""Give Turtle its own application ID so it can be installed next to Ghostty.

Ghostty's ID (com.mitchellh.ghostty) is written out literally in a lot of
places: build files, desktop entries, D-Bus paths, translations, the Xcode
project. This script replaces every one of them and renames the files that
carry the ID in their name.

It is safe to run more than once. Run it again after merging from upstream
Ghostty to convert anything upstream added:

    python3 turtle/rebrand.py

To use a different ID, change NEW_ID below before the first run.
"""

import subprocess
import sys
from pathlib import Path

OLD_ID = "com.mitchellh.ghostty"
NEW_ID = "com.turtleterm.turtle"

# The ID also appears as a path (GResource prefix, D-Bus object path).
REPLACEMENTS = [
    (OLD_ID, NEW_ID),
    (OLD_ID.replace(".", "/"), NEW_ID.replace(".", "/")),
]

# This script has to keep the old ID in it, and the fork notes mention it.
SKIP = {"turtle/rebrand.py", "turtle/README.md"}

ROOT = Path(__file__).resolve().parent.parent


def git(*args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(ROOT), *args],
        check=True,
        capture_output=True,
        text=True,
    ).stdout


def main() -> int:
    files = [f for f in git("ls-files", "-z").split("\0") if f and f not in SKIP]

    changed = 0
    for name in files:
        path = ROOT / name
        if path.is_symlink() or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue  # binary

        new_text = text
        for old, new in REPLACEMENTS:
            new_text = new_text.replace(old, new)
        if new_text != text:
            path.write_text(new_text, encoding="utf-8")
            changed += 1

    renamed = 0
    for name in files:
        new_name = name
        for old, new in REPLACEMENTS:
            new_name = new_name.replace(old, new)
        if new_name != name:
            (ROOT / new_name).parent.mkdir(parents=True, exist_ok=True)
            git("mv", name, new_name)
            renamed += 1

    print(f"rebrand: updated {changed} files, renamed {renamed} files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
