import shutil
import subprocess
import tempfile
import unittest
import wave
from pathlib import Path
from unittest.mock import patch

import numpy as np

from service.content import (
    DIMENSIONS, build_library, export_phone, load_library, measure_audio, read_json, write_json,
)


class ContentTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name)
        self.output = self.base / "generated"
        self.audio = self.base / "audio.wav"
        with wave.open(str(self.audio), "wb") as recording:
            recording.setparams((1, 2, 8000, 0, "NONE", "not compressed"))
            recording.writeframes(bytes(8000 * 2 * 3))
        self.source = self.base / "book.json"
        self.book = {
            "book_id": "book", "package_version": "1", "title": "Sample",
            "author": "Writer", "narrator": "Reader", "language": "en", "audio": self.audio.name,
            "attribution": "Synthetic fixture", "chapters": [
                {"chapter_id": "c1", "label": "Chapter 1", "start_ms": 0},
                {"chapter_id": "c2", "label": "Chapter 2", "start_ms": 1500},
            ],
            "passages": [
                {"passage_id": "p1", "chapter_id": "c1", "start_ms": 0,
                 "end_ms": 1200, "text": "Mara watched a boat."},
                {"passage_id": "p2", "chapter_id": "c2", "start_ms": 1600,
                 "end_ms": 2400, "text": "The boat docked before noon."},
            ],
        }

    def build(self, revision="rev1"):
        write_json(self.source, self.book)
        build_library(
            [self.source], self.output, revision,
            lambda text: np.eye(len(text), DIMENSIONS, dtype=np.float32),
            probe=lambda audio: 3000,
        )
        self.catalog = self.output / "catalog.json"
        self.entry = read_json(self.catalog)[0]
        return self.output / self.entry["package_location"]

    def test_phone_export_matches_service_and_encoder_rebuild_preserves_fingerprint(self):
        directory = self.build()
        self.assertEqual(
            read_json(directory / "phone/manifest.json"),
            read_json(directory / "service/manifest.json"),
        )
        previous = self.entry
        self.assertNotEqual(self.build(revision="rev2"), directory)
        self.assertEqual(previous["manifest_fingerprint"], self.entry["manifest_fingerprint"])
        phone = self.base / "phone"
        export_phone(self.output, phone)
        app = read_json(phone / "catalog.json")[0]
        loaded = load_library(self.output, "rev2")[("book", "1")].package
        self.assertEqual(app["manifest_fingerprint"], loaded.manifest_fingerprint)
        self.assertEqual((phone / app["audio"]).read_bytes(), self.audio.read_bytes())
        self.assertEqual(len(list(phone.iterdir())), 3)
        self.assertEqual(loaded.passages[1].start_ms, 1600)

    def test_bad_alignment_and_interrupted_import_keep_the_last_catalog(self):
        self.build()
        previous = self.catalog.read_bytes()
        self.book["package_version"] = "2"
        write_json(self.source, self.book)
        with patch("service.content.np.save", side_effect=OSError("disk unavailable")):
            with self.assertRaises(OSError):
                self.build()
        self.assertEqual(self.catalog.read_bytes(), previous)
        self.assertFalse(list(self.output.glob(".build-*")))

        row = self.book["passages"][1]
        for field, value in (
            ("passage_id", "p1"), ("start_ms", 1499), ("start_ms", True),
            ("end_ms", 1500), ("end_ms", 3001), ("chapter_id", "foreign"),
        ):
            with self.subTest(field=field, value=value):
                self.book["passages"][1] = row | {field: value}
                with self.assertRaises(ValueError):
                    self.build()
                self.assertEqual(self.catalog.read_bytes(), previous)
        self.assertEqual(load_library(self.output, "rev1").keys(), {("book", "1")})

    def test_changed_text_or_recording_requires_new_package_version(self):
        self.build()
        self.book["passages"][0]["text"] += " Edited."
        with self.assertRaisesRegex(ValueError, "new version"):
            self.build()
        self.book["package_version"] = "2"
        self.build()
        with self.audio.open("ab") as recording:
            recording.write(b"extra")
        with self.assertRaisesRegex(ValueError, "new version"):
            self.build()

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg required")
    def test_decoder_measures_actual_duration_and_rejects_broken_audio(self):
        self.assertEqual(measure_audio(self.audio), 3000)
        self.build()
        previous = self.catalog.read_bytes()
        self.audio.write_bytes(b"broken file")
        with self.assertRaises(subprocess.CalledProcessError):
            build_library([self.source], self.output, "rev1", lambda text: None)
        self.assertEqual(self.catalog.read_bytes(), previous)

    def test_loader_rejects_each_manifest_transcript_and_search_metadata_mismatch(self):
        directory = self.build() / "service"
        changes = {
            directory / "manifest.json": [("book_id", "other"), ("package_version", "2")],
            directory / "transcript.json": [("p1", "A different text")],
            directory / "search.json": [
                ("book_id", "other"), ("package_version", "2"), ("encoder_revision", "rev2"),
                ("transcript_hash", "wrong"), ("dimensions", 20), ("passage_ids", ["p2", "p1"]),
                ("manifest_fingerprint", "wrong"),
            ],
        }
        for path, edits in changes.items():
            original = read_json(path)
            for field, value in edits:
                with self.subTest(path=path.name, field=field):
                    write_json(path, original | {field: value})
                    with self.assertRaises(ValueError):
                        load_library(self.output, "rev1")
                    write_json(path, original)

    def test_loader_rejects_invalid_vector_count_dimensions_dtype_finite_values_and_norms(self):
        directory = self.build() / "service"
        file = directory / "vectors.npy"
        vectors = np.load(file)
        nonfinite = vectors.copy()
        nonfinite[0, 0] = np.nan
        for vector, message in (
            (vectors[:1], "count"), (vectors[:, :-1], "dimensions"),
            (vectors.astype(np.float64), "dtype"), (nonfinite, "Non-finite"),
            (vectors * 2, "unit norm"), (vectors[::-1], "hash"),
        ):
            with self.subTest(message=message):
                np.save(file, vector)
                with self.assertRaisesRegex(ValueError, message):
                    load_library(self.output, "rev1")

    def test_missing_service_package_does_not_hide_the_other_title(self):
        write_json(self.source, self.book)
        other = self.base / "another.json"
        write_json(other, self.book | {"book_id": "another"})
        build_library([self.source, other], self.output, "rev1",
                      lambda texts: np.eye(len(texts), DIMENSIONS, dtype=np.float32),
                      probe=lambda audio: 3000)
        missing = read_json(self.output / "catalog.json")[0]
        (self.output / missing["package_location"] / "service" / "manifest.json").unlink()
        with self.assertLogs("loreflow.content", "WARNING"):
            self.assertEqual(load_library(self.output, "rev1").keys(), {("another", "1")})
