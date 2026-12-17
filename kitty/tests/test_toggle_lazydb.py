import importlib.util
import os
from pathlib import Path
import sys
import tempfile
from types import ModuleType, SimpleNamespace
import unittest
from unittest.mock import Mock, patch


handler = ModuleType("kittens.tui.handler")
handler.result_handler = lambda **kwargs: lambda function: function
with patch.dict(sys.modules, {"kittens.tui.handler": handler}):
    spec = importlib.util.spec_from_file_location(
        "toggle_lazydb", Path(__file__).resolve().parents[1] / "toggle_lazydb.py"
    )
    toggle_lazydb = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(toggle_lazydb)


class ToggleLazyDBTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="lazydb 中文 ")
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name).resolve()
        self.binary = self.home / ".local/bin/lazydb"
        self.binary.parent.mkdir(parents=True)
        self.binary.write_text("#!/bin/sh\nexit 0\n")
        self.binary.chmod(0o700)
        self.selection = self.home / ".local/state/lazydb/launcher/lazydb"
        self.selection.parent.mkdir(parents=True)
        environment = patch.dict(
            os.environ, HOME=str(self.home), PATH=f"{self.binary.parent}:/opt/homebrew/bin"
        )
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("XDG_STATE_HOME", None)
        self.window = SimpleNamespace(
            cwd_of_child=str(self.home),
            child=SimpleNamespace(foreground_cmdline=["/bin/zsh"]),
            close=Mock(),
        )
        self.boss = SimpleNamespace(
            window_id_map={42: self.window},
            active_tab=SimpleNamespace(cwd=str(self.home / ".local")),
            launch=Mock(),
            show_error=Mock(),
        )

    def invoke(self):
        toggle_lazydb.handle_result([], None, 42, self.boss)

    def assert_unavailable(self):
        self.invoke()
        self.boss.launch.assert_not_called()
        self.boss.show_error.assert_called_once()
        self.assertIn("lazydb-use status", self.boss.show_error.call_args.args[1])

    def test_launches_shared_link_in_overlay_with_child_cwd_and_homebrew_path(self):
        self.selection.symlink_to(self.binary)
        self.invoke()
        self.boss.show_error.assert_not_called()
        self.boss.launch.assert_called_once_with(
            "--type=overlay", "--cwd", str(self.home), "--env",
            f"PATH=/opt/homebrew/bin:/opt/homebrew/sbin:{self.binary.parent}", str(self.selection),
        )

    def test_empty_state_home_uses_default_and_missing_child_cwd_uses_active_tab(self):
        os.environ["XDG_STATE_HOME"] = ""
        self.selection.symlink_to(self.binary)
        self.window.cwd_of_child = None
        self.invoke()
        arguments = self.boss.launch.call_args.args
        self.assertEqual(arguments[arguments.index("--cwd") + 1], self.boss.active_tab.cwd)
        self.assertEqual(arguments[-1], str(self.selection))

    def test_custom_state_home_is_respected(self):
        state = self.home / "custom state"
        os.environ["XDG_STATE_HOME"] = str(state)
        selection = state / "lazydb/launcher/lazydb"
        selection.parent.mkdir(parents=True)
        selection.symlink_to(self.binary)
        self.invoke()
        self.assertEqual(self.boss.launch.call_args.args[-1], str(selection))

    def test_next_open_follows_switched_link(self):
        self.selection.symlink_to(self.binary)
        self.invoke()
        self.assertEqual(Path(self.boss.launch.call_args.args[-1]).resolve(), self.binary)
        debug = self.home / "debug/lazydb"
        debug.parent.mkdir()
        debug.write_text("#!/bin/sh\nexit 0\n")
        debug.chmod(0o700)
        self.selection.unlink()
        self.selection.symlink_to(debug)
        self.boss.launch.reset_mock()
        self.invoke()
        self.assertEqual(Path(self.boss.launch.call_args.args[-1]).resolve(), debug)

    def test_relative_state_home_is_rejected(self):
        os.environ["XDG_STATE_HOME"] = "relative"
        self.selection.symlink_to(self.binary)
        self.assert_unavailable()
        self.assertIn("XDG_STATE_HOME", self.boss.show_error.call_args.args[1])

    def test_missing_selection_never_falls_back_to_path(self):
        self.assert_unavailable()

    def test_missing_build_never_falls_back_to_path(self):
        self.selection.symlink_to(self.home / "debug/lazydb")
        self.assert_unavailable()

    def test_non_executable_selection_is_rejected(self):
        self.binary.chmod(0o600)
        self.selection.symlink_to(self.binary)
        self.assert_unavailable()

    def test_unmanaged_file_is_rejected(self):
        self.selection.write_text("#!/bin/sh\nexit 0\n")
        self.selection.chmod(0o700)
        self.assert_unavailable()

    def test_closes_running_lazydb_even_when_selection_is_missing(self):
        self.window.child.foreground_cmdline = [str(self.selection)]
        self.invoke()
        self.window.close.assert_called_once()
        self.boss.launch.assert_not_called()
        self.boss.show_error.assert_not_called()

    def test_closed_window_is_ignored(self):
        self.boss.window_id_map.clear()
        self.invoke()
        self.boss.launch.assert_not_called()
        self.boss.show_error.assert_not_called()


if __name__ == "__main__":
    unittest.main()
