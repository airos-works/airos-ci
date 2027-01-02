"""Test the font-cache image step without a guest or a real BFS partition."""

import hashlib
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch


spec = importlib.util.spec_from_file_location("font_cache",
    Path(__file__).with_name("font-cache.py"))
cache = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cache)


class FontCacheTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.image = self.work / "image.iso"
        self.image.write_bytes(b"original")
        self.data = bytes(range(256))

    def collect(self, size, digest):
        def start(command):
            (self.work / "serial.log").write_text(
                f"boot\nFONT-CACHE-READY {size} {digest}\n")
            (self.work / "output.raw").write_bytes(self.data)
            return guest

        # Simulate the file copy and the emulator launch.
        guest = MagicMock()
        guest.__enter__.return_value = guest
        guest.poll.return_value = None
        with patch.object(cache.feed, "bfs_shell") as bfs, \
                patch.object(cache.subprocess, "Popen", side_effect=start), \
                patch.object(cache.subprocess, "run", side_effect=self.copy):
            try:
                return cache.collect("x86_64", self.image, ".", self.work)
            finally:
                self.assertEqual(bfs.call_args.args[1], str(self.work / "boot.img"))
                guest.terminate.assert_called_once()
                self.assertEqual(self.image.read_bytes(), b"original")

    def copy(self, command, check):
        cache.shutil.copyfile(command[-2], command[-1])

    def test_transfer(self):
        self.assertEqual(self.collect(len(self.data),
            hashlib.sha256(self.data).hexdigest()), self.data)

    def test_transfer_errors(self):
        for size in (0, 20, len(self.data), cache.MAX_SIZE + 1):
            with self.subTest(size=size), self.assertRaises(ValueError):
                self.collect(size, "0" * 64)

    def test_best_effort_only_before_install(self):
        args = ["font-cache.py", "arm64", str(self.image), ".", "--best-effort"]
        with patch.object(sys, "argv", args), patch.object(cache, "collect") as collect, \
                patch.object(cache, "install") as install:
            collect.side_effect = RuntimeError("guest timeout")
            cache.main()
            install.assert_not_called()
            collect.side_effect = None
            collect.return_value = self.data
            install.side_effect = RuntimeError("install failed")
            with self.assertRaisesRegex(RuntimeError, "install failed"):
                cache.main()

    def test_mismatched_readback(self):
        with patch.object(cache.feed, "bfs_shell"):
            (self.work / "check").write_bytes(self.data[:-1])
            with self.assertRaisesRegex(RuntimeError, "readback"):
                cache.install(self.image, ".", self.work, self.data)


if __name__ == "__main__":
    unittest.main()
