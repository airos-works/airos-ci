"""Regression coverage for the guest serial collector and offline comparisons."""
import json
from pathlib import Path
import tempfile
import unittest

import airbench


def row(name, lower, median):
    return dict(id=name, name=name, category="Tests", unit="ms" if lower else "MiB/s",
                lower=lower, median=median, mad=1,
                samples=[median + n for n in (1, -2, 0, 2, -1)])


def sample():
    return dict(schema=1, profile="quick", arch="x86_64", cpu="Guest <CPU>", cpus=4,
                workers=4, filesystem="bfs", kernel="kernel_x86_64", revision="hrev1",
                compiler="13.3", memory_mib=4096, used_mib=170, uptime_s=4.5, started=123,
                results=[row("copy", False, 100), row("port", True, 20)]
                        + [row(f"other{i}", False, 100) for i in range(12)])


class AirBench(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def build(self, stamp, run, boot="bios-cd"):
        directory = self.root / stamp
        directory.mkdir()
        (directory / "smoke.log").write_text("SMOKE PASS: x86_64\n")
        (directory / "manifest.json").write_text(json.dumps(dict(target="x86_64",
            haiku=dict(commit=stamp), built=stamp, image_bytes=12345, toolchain=dict(gcc="13"))))
        log = "boot: firmware 320 ms, boot loader 1492 ms before the kernel\n"
        log += "".join("AIRBENCH " + line + "\r\nunrelated\r\n"
                       for line in json.dumps(run, indent=1).splitlines())
        (directory / "serial.log").write_text(log)
        airbench.collect(directory, self.root, [boot])
        return directory

    def test_history(self):
        self.build("2001", sample())
        self.build("2002", dict(sample(), cpu="Other"))
        self.build("2003", sample(), "uefi-nvme-kdebug2")
        bad = self.build("2004", sample())
        (bad / "smoke.log").write_text("SMOKE FAIL: x86_64")
        run = sample()
        run["results"][:2] = [row("port", True, 10), row("copy", False, 200)]
        directory = self.build("2005", run)
        page = (directory / "airbench.html").read_text()
        self.assertIn("Reference (100) · 2001", page)
        self.assertIn(f"<strong>{100 * 4**(1/14):.1f}</strong>", page)
        self.assertEqual(page.count("+100.0% *"), 2)
        self.assertIn("Guest &lt;CPU&gt;", page)
        saved = json.loads((directory / "airbench.json").read_text())["boots"]["bios-cd"]
        self.assertEqual(saved["results"], run["results"])
        self.assertEqual(saved["loader_ms"], 1492)

    def test_bad_data(self):
        for change in (dict(samples=[1]), dict(mad=-1), dict(median=float("nan")),
                       dict(samples=[1, 2, 3, 4, float("inf")]), dict(id="port")):
            with self.subTest(change=change), self.assertRaises(ValueError):
                run = sample()
                run["results"][0].update(change)
                airbench.validate(run)
        broken = self.root / "truncated"
        broken.write_text('AIRBENCH {"schema":1,\r\n')
        with self.assertRaises(ValueError):
            airbench.from_serial(broken)

        lost = sample()
        lost["results"].pop()
        broken.write_text("AIRBENCH " + json.dumps(lost))
        with self.assertRaises(ValueError):
            airbench.from_serial(broken)

    def test_saved_runs(self):
        a, b, out = [self.root / name for name in ("a.json", "b.json", "report.html")]
        a.write_text(json.dumps(sample()))
        for change in (dict(workers=1), dict(filesystem="ramfs"), dict(memory_mib=8192),
                       dict(results=[row("port", True, 10)])):
            b.write_text(json.dumps(dict(sample(), **change)))
            with self.assertRaises(ValueError):
                airbench.compare(a, b, out)
        b.write_text(json.dumps(dict(sample(), revision="hrev2")))
        airbench.compare(a, b, out)
        self.assertIn("<strong>100.0</strong>", out.read_text())
        with self.assertRaises(ValueError):
            airbench.compare(a, b, a)
