"""Exercise private rollback staging without requiring a private source archive."""

import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import stage_rollback as rollback


class RollbackTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.source = self.root / "0181"
        self.destination = self.root / "output"
        for directory in (rollback.AI, rollback.SPEECH, rollback.LOCK.parent):
            (self.source / directory).mkdir(parents=True)
        (self.source / "VERSION").write_text("0.18.1")
        (self.source / "Siloquy/Services/RollbackPreferences.swift").write_text("classic settings")
        self.manager = rollback.SPEECH / "FluidAudioModelManager.swift"
        self.service = rollback.SPEECH / "FluidAudioTranscriptionService.swift"
        (self.source / self.manager).write_text(
            "AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version)\n"
            "if isRetry { try resetModels(version) }")
        (self.source / self.service).write_text(
            "try await AsrModels.downloadAndLoad(\n                configuration: nil,\n"
            "                version: version\n            )")
        self.archives = {}
        known = patch.object(rollback, "ARCHIVES", self.archives)
        known.start()
        self.addCleanup(known.stop)
        self.runtime = rollback.runtime(json.loads((rollback.ROOT / rollback.LOCK).read_text()))
        self.other = {"identity": "another-library", "state": {"version": "1.2.3"}}
        self.prepare("0.17.1")

    def prepare(self, version):
        (self.source / rollback.PROJECT).write_text("version = " + version + ";")
        runtime = dict(self.runtime, state={"version": version})
        (self.source / rollback.LOCK).write_text(json.dumps(
            {"originHash": "old", "version": 3, "pins": [self.other, runtime]}))
        names = ["GemmaService.swift", "LocalEngineLoader.swift"]
        if version == "0.21.0":
            names.append("GemmaModelFile.swift")
        self.archives[version] = {}
        for name in names:
            data = (version + name).encode()
            (self.source / rollback.AI / name).write_bytes(data)
            self.archives[version][name] = hashlib.sha256(data).hexdigest()

    def test_classic_rollback_stages_both_model_readers(self):
        rollback.stage(self.source, self.destination)
        self.assertEqual((self.destination / rollback.PROJECT).read_text(), "version = 0.21.0;")
        lock = json.loads((self.destination / rollback.LOCK).read_text())
        self.assertEqual(lock, {"version": 2, "pins": [self.other, self.runtime]})
        self.assertEqual((self.destination / "Siloquy/Services/RollbackPreferences.swift").read_text(),
                         "classic settings")
        for path in rollback.READERS:
            self.assertEqual((self.destination / path).read_bytes(), (rollback.ROOT / path).read_bytes())
        self.assertTrue((self.destination / rollback.SPEECH / "ParakeetInstallation.swift").is_file())
        self.assertTrue((self.destination / rollback.SPEECH / "RollbackParakeet.swift").is_file())
        self.assertIn("RollbackParakeet.modelsExist", (self.destination / self.manager).read_text())
        self.assertIn("if isRetry || RollbackParakeet.needsRepair", (self.destination / self.manager).read_text())
        self.assertIn("RollbackParakeet.load", (self.destination / self.service).read_text())
        self.assertNotIn("downloadAndLoad", (self.destination / self.service).read_text())
        self.assertIn("downloadAndLoad", (self.source / self.service).read_text())

    def test_beta_two_archive_replaces_obsolete_reader_only_in_output(self):
        self.prepare("0.21.0")
        rollback.stage(self.source, self.destination)
        old = rollback.AI / "GemmaModelFile.swift"
        self.assertTrue((self.source / old).is_file())
        self.assertFalse((self.destination / old).exists())
        self.assertTrue((self.destination / "Siloquy/Services/LocalModelFile.swift").is_file())

    def test_missing_overlay_input_is_caught_before_copying(self):
        with patch.object(rollback, "ADAPTER", Path("missing.swift")), \
                patch.object(rollback.shutil, "copytree") as copy:
            with self.assertRaises(FileNotFoundError):
                rollback.stage(self.source, self.destination)
            copy.assert_not_called()
        self.assertFalse(self.destination.exists())
        rollback.stage(self.source, self.destination)

    def test_failed_overlay_write_leaves_clean_retry(self):
        with patch.object(rollback.shutil, "copyfile", side_effect=OSError("out of space")):
            with self.assertRaises(OSError):
                rollback.stage(self.source, self.destination)
        self.assertEqual(list(self.root.iterdir()), [self.source])
        rollback.stage(self.source, self.destination)

    def test_changed_source_and_existing_destination_are_rejected(self):
        (self.source / self.service).write_text("different loader")
        with self.assertRaises(ValueError):
            rollback.stage(self.source, self.destination)
        self.assertFalse(self.destination.exists())
        self.destination.mkdir()
        with self.assertRaisesRegex(ValueError, "new directory"):
            rollback.stage(self.source, self.destination)


if __name__ == "__main__":
    unittest.main()
