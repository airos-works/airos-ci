"""Regression tests for the airStore transition in System Updater feeds."""
import json
from pathlib import Path
import runpy
import tempfile
from types import SimpleNamespace
import unittest

feed = runpy.run_path(str(Path(__file__).with_name("release-feed.py")))


class StoreTransition(unittest.TestCase):
    def test_existing_installations(self):
        # Publish two consecutive lean builds after a bundled one. Only a
        # machine that already has an app should receive an optional entry.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            staged = root / "image/release"
            (staged / "packages").mkdir(parents=True)
            args = SimpleNamespace(image_dir=root / "image", target="arm64",
                tools=None, feed=root / "feed", haiku_source=None)

            def publish(number, names):
                packages = []
                for name in names:
                    path = staged / "packages" / (name + "-1-1-arm64.hpkg")
                    path.write_bytes(name.encode())
                    packages.append(dict(name=name, version="1-1", file=path.name,
                        size=path.stat().st_size, sha256=feed["sha256"](path)))
                release = dict(target="arm64", id=str(number), version=str(number),
                    packages=packages)
                (staged / "release.json").write_text(json.dumps(release))
                feed["command_publish"](args)
                for path in (staged / "packages").iterdir():
                    path.unlink()
                index = json.loads((args.feed / "index.json").read_text())
                latest = index["builds"][0]
                return latest, json.loads((args.feed / latest["manifest"]).read_text())

            bundled = ["deckcraft", "aurora", "proton_bridge", "qsystray"]
            publish(1, bundled + ["obsolete"])
            for n in [2, 3]:
                latest, release = publish(n, ["airstore"])
                by_id = {p["name"]: p for p in release["packages"]}
                self.assertEqual(set(by_id), set(bundled + ["airstore"]))
                self.assertEqual(latest["size"], len("airstore"))
                for name in bundled:
                    self.assertTrue(by_id[name]["optional"])
                    self.assertTrue((args.feed / "packages" / by_id[name]["sha256"]
                        / by_id[name]["file"]).is_file())
                self.assertFalse(by_id["airstore"].get("optional", False))

    def test_no_store(self):
        new = {"packages": []}
        feed["retain_store_apps"]({"packages": [{"name": "msga"}]}, new)
        self.assertFalse(new["packages"])


if __name__ == "__main__":
    unittest.main()
