#!/usr/bin/env python3
"""Select the LazyDB executable used by Kitty and Neovim."""

from datetime import datetime
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


HOME = Path.home()
TARGET = HOME / "Library/Caches/lazydb-target"
ENTRIES = {
    "stable": HOME / ".local/bin/lazydb",
    "debug": TARGET / "debug/lazydb",
    "release": TARGET / "release/lazydb",
}
USAGE = "Usage: lazydb-use [stable|debug|release|status|path]"


def selection_path():
    state = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local/state")
    if not state.is_absolute():
        raise ValueError("XDG_STATE_HOME must be an absolute path.")
    return state / "lazydb/launcher/lazydb"


def selected(link):
    try:
        metadata = link.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISLNK(metadata.st_mode):
        raise ValueError(f"Refusing to replace a non-symlink at {link}")
    # Compare entries before resolving them, even if a build has been cleaned.
    target = Path(os.path.abspath(link.parent / os.readlink(link)))
    for mode, entry in ENTRIES.items():
        if target == entry:
            return mode
    raise ValueError(f"Unknown selection target at {link} -> {target}")


def executable(mode):
    entry = ENTRIES[mode]
    try:
        target = entry.resolve(strict=True)
        if target.is_file() and os.access(target, os.X_OK):
            return target
    except (OSError, RuntimeError):
        pass
    hint = "Install LazyDB or select an available local build."
    if mode != "stable":
        flag = " --release" if mode == "release" else ""
        hint = (
            f"Run cd ~/workspace/tui/lazydb && cargo build --locked{flag} --bin lazydb"
            "\nOr run lazydb-use stable."
        )
    raise ValueError(f"The {mode} executable is unavailable or not executable: {entry}\n{hint}")


def select(link, mode):
    target = executable(mode)
    existing = selected(link)
    if existing is None:
        link.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        link.symlink_to(ENTRIES[mode])
    elif existing != mode:
        # Keep the entry path so installer upgrades and rebuilds take effect.
        with tempfile.TemporaryDirectory(dir=link.parent) as directory:
            temporary = Path(directory) / "lazydb"
            temporary.symlink_to(ENTRIES[mode])
            os.replace(temporary, link)
    return target


def status(mode, target):
    version = subprocess.run(
        [str(target), "--version"], capture_output=True, text=True, check=True, timeout=2
    )
    mtime = target.stat().st_mtime
    # Native archives use a fixed timestamp at the Unix epoch.
    if mode == "stable" and mtime <= 1:
        modified = "unknown (fixed archive timestamp)"
    else:
        modified = datetime.fromtimestamp(mtime).astimezone().isoformat(timespec="seconds")
    print(f"Selected: {mode}\nEntry: {ENTRIES[mode]}\nExecutable: {target}")
    print(f"Modified: {modified}\nVersion: {version.stdout.strip()}")


def main(args):
    if args in (["-h"], ["--help"]):
        print(USAGE)
        print("Select a build for new LazyDB sessions in Kitty and Neovim.")
        print("stable uses the installed release. debug and release use local Cargo builds.")
        print("status shows the selection (default). path prints only the resolved executable.")
        return 0
    command = args[0] if args else "status"
    try:
        if len(args) > 1 or command not in (*ENTRIES, "status", "path"):
            raise ValueError(USAGE)
        link = selection_path()
        if command in ENTRIES:
            target = select(link, command)
            print(f"Selected: {command}\nExecutable: {target}")
        else:
            mode = selected(link)
            if mode is None:
                raise ValueError("No selection yet. Run lazydb-use stable.")
            target = executable(mode)
            if command == "path":
                print(target)
            else:
                status(mode, target)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"lazydb-use: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
