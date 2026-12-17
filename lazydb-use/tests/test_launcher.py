import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


LAUNCHER = Path(__file__).resolve().parents[1] / "launcher.py"
SELECTION = Path("lazydb/launcher/lazydb")


class LauncherTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="lazydb 测试 ")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.env = {"HOME": str(self.home), "PATH": os.defpath}
        self.link = self.home / ".local/state" / SELECTION
        self.stable = self.home / ".local/bin/lazydb"
        self.current = self.home / "lazydb/current"
        self.current.parent.mkdir()
        self.current.symlink_to("releases/1")
        self.stable.parent.mkdir(parents=True)
        self.stable.symlink_to(self.current / "lazydb")
        target = self.home / "Library/Caches/lazydb-target"
        self.debug = target / "debug/lazydb"
        self.release = target / "release/lazydb"
        for binary in (self.stable.resolve(), self.debug, self.release):
            self.make_binary(binary)

    def make_binary(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('#!/bin/sh\n[ "$1" = "--version" ] || exit 42\necho "lazydb fixture"\n')
        path.chmod(0o700)

    def cli(self, *args, fail=False):
        result = subprocess.run(
            [sys.executable, str(LAUNCHER), *args], env=self.env, cwd=self.home,
            capture_output=True, text=True, timeout=5,
        )
        if fail:
            self.assertNotEqual(result.returncode, 0, args)
            self.assertEqual(result.stdout, "")
            return result.stderr
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_reads_require_initialization(self):
        for command in ("status", "path"):
            self.assertIn("lazydb-use stable", self.cli(command, fail=True))
        self.assertFalse(self.link.is_symlink())

    def test_switch_and_report_each_entry(self):
        for mode, entry in (("stable", self.stable), ("debug", self.debug), ("release", self.release)):
            with self.subTest(mode=mode):
                self.cli(mode)
                self.assertEqual(self.link.readlink(), entry)
                self.assertEqual(self.cli("path"), f"{entry.resolve()}\n")
                status = self.cli()
                self.assertEqual(status, self.cli("status"))
                for field in (
                    f"Selected: {mode}", f"Entry: {entry}", f"Executable: {entry.resolve()}",
                    "Modified:", "lazydb fixture",
                ):
                    self.assertIn(field, status)
                self.assertEqual(list(self.link.parent.iterdir()), [self.link])
                self.assertEqual(self.stable.readlink(), self.current / "lazydb")

    def test_stable_follows_installer_upgrade(self):
        self.cli("stable")
        os.utime(self.stable, (1, 1))
        self.assertIn("fixed archive timestamp", self.cli("status"))
        upgraded = self.home / "lazydb/releases/2/lazydb"
        self.make_binary(upgraded)
        self.current.unlink()
        self.current.symlink_to("releases/2")
        self.assertEqual(self.cli("path"), f"{upgraded}\n")

    def test_selection_and_path_do_not_run_the_program(self):
        self.debug.write_text("#!/bin/sh\nexit 42\n")
        self.cli("debug")
        self.assertEqual(self.cli("path"), f"{self.debug}\n")
        self.cli("status", fail=True)

    def test_failed_switch_keeps_old_entry(self):
        self.cli("stable")
        self.debug.unlink()
        self.release.chmod(0o600)
        for args in (("debug",), ("release",), ("unknown",), ("stable", "debug")):
            self.cli(*args, fail=True)
            self.assertEqual(self.link.readlink(), self.stable)

    def test_broken_build_requires_explicit_recovery(self):
        self.cli("stable")
        self.cli("debug")
        self.debug.unlink()
        self.cli("path", fail=True)
        self.assertEqual(self.link.readlink(), self.debug)
        self.cli("stable")
        self.assertEqual(self.link.resolve(strict=True), self.stable.resolve())

    def test_foreign_file_or_link_is_never_replaced(self):
        self.link.parent.mkdir(parents=True)
        self.link.write_text("keep")
        self.cli("stable", fail=True)
        self.assertEqual(self.link.read_text(), "keep")
        self.link.unlink()
        self.link.symlink_to(self.stable.resolve())
        self.cli("path", fail=True)
        self.cli("stable", fail=True)
        self.assertEqual(self.link.readlink(), self.stable.resolve())

    def test_xdg_state_requires_absolute_path(self):
        self.env["XDG_STATE_HOME"] = "relative"
        self.cli("stable", fail=True)
        state = self.home / "custom state"
        self.env["XDG_STATE_HOME"] = str(state)
        self.cli("stable")
        self.assertEqual((state / SELECTION).readlink(), self.stable)
        self.assertEqual(self.cli("path"), f"{self.stable.resolve()}\n")
        self.assertFalse(self.link.parent.exists())


if __name__ == "__main__":
    unittest.main()
