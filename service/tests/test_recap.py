import json
import tempfile
import unittest
from pathlib import Path

from service.content import LoadedBook
from service.help_contract import ContentPackage, Passage, parse_help_request
from service.recap import load_reviewed_recaps, reviewed_points


class ReviewedRecapTest(unittest.TestCase):
    def setUp(self):
        self.identity = ("book", "v1")
        self.package = ContentPackage("exact", 260_000, (
            Passage("p1", "chapter", 0, 10_000, "A stranger admitted the visitor."),
            Passage("p2", "chapter", 21_000, 30_000, "Two people looked for the map."),
            Passage("p3", "chapter", 71_000, 80_000, "A bell rang."),
            Passage("p4", "chapter", 109_000, 110_000, "The visitor found the map."),
            Passage("p5", "chapter", 169_000, 170_000, "They followed the map outside."),
            Passage("p6", "chapter", 199_000, 200_000, "The visitor found the old bridge."),
        ))
        self.library = {self.identity: LoadedBook(self.package, None)}
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.path = self.root / "book" / "v1.json"
        self.path.parent.mkdir()

    def load(self, events, fingerprint="exact"):
        self.path.write_text(json.dumps({"manifest_fingerprint": fingerprint, "events": events}))
        return load_reviewed_recaps(self.root, self.library)

    def request(self, mode, cutoff):
        return parse_help_request({"request_id": "recap", "book_id": "book", "package_version": "v1",
                                   "manifest_fingerprint": "exact", "cutoff_ms": cutoff, "mode": mode},
                                  {self.identity: self.package})

    def test_story_includes_setup_and_turn_but_not_an_unfinished_event(self):
        events = [
            {"text": passage.text, "source_ids": [passage.passage_id]} | role
            for passage, role in zip(self.package.passages,
                                     ({}, {"role": "setup"}, {}, {"role": "turn"}, {}, {}), strict=True)
        ]
        reviewed = self.load(events)[self.identity]
        result = reviewed_points(reviewed, self.request("recap_story", 199_999))
        self.assertEqual([point.sources[0].passage_id for point in result], ["p2", "p4", "p5"])
        result = reviewed_points(reviewed, self.request("recap_story", 200_000))
        self.assertEqual([point.sources[0].passage_id for point in result], ["p2", "p4", "p6"])

    def test_all_recent_sources_must_fit_the_inclusive_window(self):
        reviewed = self.load([{"text": "They found and followed the map.", "source_ids": ["p4", "p5"]}])[self.identity]
        self.assertEqual(reviewed_points(reviewed, self.request("recap_recent", 169_999)), ())
        result = reviewed_points(reviewed, self.request("recap_recent", 170_000))
        self.assertEqual(len(result), 1)
        self.assertEqual(reviewed_points(reviewed, self.request("recap_recent", 170_001)), ())

    def test_ignores_other_editions_and_rejects_invalid_matching_data(self):
        self.assertEqual(self.load([], fingerprint="different-edition"), {})
        for invalid in ({}, "", [{"text": "A claim was made.", "source_ids": ["other"]}],
                        [{"text": "A claim was made.", "source_ids": ["p1"], "role": "unexpected"}]):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                self.load(invalid)
