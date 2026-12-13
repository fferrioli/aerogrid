import json
import plistlib
import subprocess
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import iterate
import install


class IterationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        paths = patch.multiple(install, APPS=root / "Applications", HOME=root, SUPPORT=root / "data",
                               BACKUPS=root / "data/backups/new")
        paths.start()
        self.addCleanup(paths.stop)
        install.APPS.mkdir()
        install.SUPPORT.mkdir()
        self.staged = []
        for name in [iterate.APP, iterate.SERVICE]:
            installed = install.APPS / name
            installed.mkdir()
            (installed / "binary").write_text("old")
            new = root / name
            new.mkdir()
            (new / "binary").write_text("new")
            self.staged.append(new)
        cli = install.APPS / iterate.SERVICE / "Contents/Resources/aerospace"
        (install.SUPPORT / "config.json").write_text(json.dumps(dict(backendPath=str(cli))) + "\n")
        (install.SUPPORT / "state.json").write_bytes(b"original map")
        self.health = dict(backendReady=True, accessibilityGranted=True, gestureInputReady=True, paused=False,
                           managementEnabled=True, pauseChanging=False, reconciliationGate="open")
        (install.SUPPORT / "health.json").write_text(json.dumps(self.health))

    def testNoQuitOnMissingRotatedOrAdHocRequirement(self):
        stable = 'identifier "app" and certificate leaf = H"1"'
        for requirement in [None, 'cdhash H"abc"', 'identifier "app" and certificate leaf = H"2"']:
            with self.subTest(requirement=requirement), patch.object(install, "signing_identity", return_value="1"), \
                    patch.object(install, "stage_bundles", return_value=self.staged), \
                    patch.object(install, "designated_requirement", side_effect=[stable, stable, requirement, stable]), \
                    patch.object(iterate, "quit_controller") as quit_app, patch.object(iterate.subprocess, "run") as run:
                with self.assertRaises(RuntimeError):
                    iterate.iterate(False)
                quit_app.assert_not_called()
                run.assert_not_called()

    def testHealthRequiresPermissionsAndOpenSessionButAllowsPaused(self):
        self.assertTrue(iterate.ready(self.health, False))
        for key in ["accessibilityGranted", "gestureInputReady", "backendReady", "managementEnabled", "reconciliationGate"]:
            self.assertFalse(iterate.ready(dict(self.health, **{key: False}), False))
        paused = dict(self.health, paused=True, managementEnabled=False, gestureInputReady=False)
        self.assertTrue(iterate.ready(paused, True))
        self.assertFalse(iterate.ready(paused, False))

    def testDivergedMissingOrOlderCommitCannotReplaceTheLiveVersion(self):
        installed = install.APPS / iterate.APP
        candidate = self.staged[0]
        for path, revision in [(installed, "a" * 40), (candidate, "b" * 40)]:
            (path / "Contents").mkdir()
            (path / "Contents/Info.plist").write_bytes(plistlib.dumps({"AeroGridRevision": revision}))
        for code in [1, 128]:
            with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], code)) as run:
                with self.assertRaisesRegex(RuntimeError, "no incluye"):
                    iterate.check_revision(candidate)
                self.assertEqual(run.call_args.args[0][-4:], ["merge-base", "--is-ancestor", "a" * 40, "b" * 40])
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0)):
            iterate.check_revision(candidate)

    def testMapCheckDetectsLostFullscreenAndGeometryButIgnoresOrdering(self):
        path = install.SUPPORT / "state.json"
        spaces = [{"id": "one", "column": 1}, {"id": "two", "nativeWindow": {"id": 16}}]
        def sample():
            path.write_text(json.dumps({"dynamicMap": {"spaces": spaces}}))
            return iterate.arrangement(path)
        baseline = sample()
        spaces[0].update(dormant=False, spanColumns=1, spanRows=1)
        spaces.reverse()
        self.assertEqual(baseline, sample())
        spaces[1]["dormant"] = True
        self.assertNotEqual(baseline, sample())
        spaces[1]["dormant"] = False
        spaces[0].pop("nativeWindow")
        self.assertNotEqual(baseline, sample())
        spaces.pop(0)
        self.assertNotEqual(baseline, sample())

    def testPreflightLeavesLiveAppsAndFilesAlone(self):
        with patch.object(install, "signing_identity", return_value="1"), \
                patch.object(install, "stage_bundles", return_value=self.staged), \
                patch.object(install, "designated_requirement", return_value="certificate leaf"), \
                patch.object(iterate, "check_revision"), patch.object(iterate, "arrangement"), \
                patch.object(install, "validate_configuration"), patch.object(iterate, "service_ready", return_value=True), \
                patch.object(iterate, "quit_controller") as quit_app, patch.object(iterate.subprocess, "run") as run:
            iterate.iterate(True)
            quit_app.assert_not_called()
            run.assert_not_called()
            self.assertFalse(install.BACKUPS.exists())

    def testBundleOnlyCommitBacksUpWithoutRewritingConfigMapOrLinks(self):
        config = (install.SUPPORT / "config.json").read_bytes()
        install.commit_install(self.staged, {}, None, None, None, bundles_only=True)
        self.assertEqual((install.SUPPORT / "config.json").read_bytes(), config)
        self.assertEqual((install.BACKUPS / "state.json").read_bytes(), b"original map")
        self.assertEqual((install.SUPPORT / "state.json").read_bytes(), b"original map")
        self.assertFalse((install.HOME / ".local/bin/aerogrid").exists())
        for bundle in self.staged:
            self.assertEqual((install.BACKUPS / bundle.name / "binary").read_text(), "old")
            self.assertEqual((install.APPS / bundle.name / "binary").read_text(), "new")

    def testSecondReplacementFailureRollsBackFirstBundle(self):
        self.staged[1].rename(self.staged[1].with_suffix(".missing"))
        with self.assertRaises(FileNotFoundError):
            install.commit_install(self.staged, {}, None, None, None, bundles_only=True)
        for bundle in self.staged:
            self.assertEqual((install.APPS / bundle.name / "binary").read_text(), "old")
