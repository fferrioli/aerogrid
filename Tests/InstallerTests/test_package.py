import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import package


class PortablePackageTests(unittest.TestCase):
    def testCompletePackageIncludesNoticesSigningHelperAndWorkingChecksums(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "test.zip"
            package.package(path)
            with zipfile.ZipFile(path) as archive:
                folder = "AeroGrid-AppleSilicon/"
                files = json.loads(archive.read(folder + "package-manifest.json"))["files"]
                for name in ["scripts/setup-signing.py", "Licenses/AeroSpace-MIT.txt", "vendor/SwipeAeroSpace/LICENSE",
                             "scripts/install.py", "vendor/python/LICENSE-tomlkit"]:
                    self.assertIn(name, files)
                for name in ["Install AeroGrid.command", "Uninstall AeroGrid.command"]:
                    self.assertTrue((archive.getinfo(folder + name).external_attr >> 16) & 0o111)
                for name, expected in files.items():
                    self.assertEqual(hashlib.sha256(archive.read(folder + name)).hexdigest(), expected)
                    self.assertNotIn(Path(name).name, {"config.json", "state.json", "setups.json", "health.json"})
