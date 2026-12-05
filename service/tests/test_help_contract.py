import unittest

from service.help_contract import (
    ContentPackage,
    HelpRequestError,
    Passage,
    Quotation,
    eligible_passages,
    parse_help_request,
    resolve_quotations,
)


class HelpContractTest(unittest.TestCase):
    def setUp(self):
        self.first = Passage("p1", "ch1", 8_000, 10_000, "Mara went ashore.")
        self.last = Passage("p2", "ch1", 10_000, 11_000, "She warned the village.")
        self.future = Passage("p3", "ch1", 11_000, 12_000, "Mara was the captain.")
        self.other = Passage("p1", "ch1", 0, 2000, "Mara found the captain's map.")
        self.packages = {
            ("a", "1"): ContentPackage("a1", 100_000, (self.first, self.last, self.future)),
            ("b", "1"): ContentPackage("b1", 100_000, (self.other,)),
        }
        self.body = dict(
            request_id="r1", book_id="a", package_version="1",
            manifest_fingerprint="a1", cutoff_ms=11_000,
            mode="question", question="  Who went ashore?  ",
        )

    def assert_status(self, body, expected):
        with self.assertRaises(HelpRequestError) as error:
            parse_help_request(body, self.packages)
        self.assertEqual(error.exception.status, expected)

    def evidence(self, **changes):
        return eligible_passages(parse_help_request(self.body | changes, self.packages))

    def test_u_s01_valid_request_uses_exact_package_and_preserves_words(self):
        request = parse_help_request(self.body, self.packages)
        self.assertIs(request.package, self.packages[("a", "1")])
        self.assertEqual(request.question, "Who went ashore?")
        self.assertEqual(
            (request.request_id, request.book_id, request.package_version,
             request.manifest_fingerprint, request.cutoff_ms, request.mode),
            ("r1", "a", "1", "a1", 11_000, "question"),
        )
        request = parse_help_request(
            self.body | {"question": " " + "x" * 1000 + " ", "clarification": "y" * 120},
            self.packages,
        )
        self.assertEqual(request.question, "x" * 1000)
        self.assertEqual(request.clarification, "y" * 120)

    def test_u_s01_missing_or_invalid_request_fields_return_422(self):
        self.assert_status([], 422)
        for field in self.body:
            with self.subTest(missing=field):
                self.assert_status({k: v for k, v in self.body.items() if k != field}, 422)
        for field, value in (
            ("request_id", " "), ("book_id", False), ("package_version", 1),
            ("manifest_fingerprint", None), ("cutoff_ms", True), ("cutoff_ms", -1),
            ("cutoff_ms", 100_001), ("cutoff_ms", 10.0), ("cutoff_ms", "11000"),
            ("mode", "unknown"), ("question", "   "), ("question", "x" * 1001),
            ("clarification", ""), ("clarification", None), ("clarification", "c" * 121),
        ):
            with self.subTest(field=field, value=value):
                self.assert_status(self.body | {field: value}, 422)

    def test_u_s01_recap_cannot_include_question_or_clarification(self):
        for mode in ("recap_recent", "recap_story"):
            valid = {k: v for k, v in self.body.items() if k != "question"} | {"mode": mode}
            with self.subTest(mode=mode):
                request = parse_help_request(valid, self.packages)
                self.assertIsNone(request.question)
                self.assert_status(valid | {"question": "Who?"}, 422)
                self.assert_status(valid | {"clarification": "Mara"}, 422)

    def test_u_s02_unknown_identity_or_mismatched_fingerprint_returns_409(self):
        for changes in (
            {"book_id": "unknown"}, {"package_version": "2"},
            {"manifest_fingerprint": "b1"}, {"book_id": "b"},
        ):
            with self.subTest(**changes):
                self.assert_status(self.body | changes, 409)

    def test_u_s03_cutoff_is_inclusive_and_excludes_a_partly_heard_sentence(self):
        self.assertEqual(self.evidence(cutoff_ms=0), ())
        self.assertEqual(self.evidence(cutoff_ms=10_999), (self.first,))
        self.assertEqual(self.evidence(), (self.first, self.last))
        self.assertEqual(self.evidence(cutoff_ms=100_000), (self.first, self.last, self.future))

    def test_u_s03_foreign_passage_with_same_id_is_never_a_candidate(self):
        self.assertEqual(self.evidence(book_id="b", manifest_fingerprint="b1"), (self.other,))
        self.assertNotIn(self.other, self.evidence())

    def test_u_s04_recent_recap_includes_both_window_boundaries(self):
        before = Passage("p4", "ch2", 79_000, 79_999, "Earlier.")
        start = Passage("p5", "ch2", 79_999, 80_000, "Start.")
        end = Passage("p6", "ch3", 139_000, 140_000, "End.")
        after = Passage("p7", "ch3", 140_000, 140_001, "Later.")
        self.packages[("a", "1")] = ContentPackage("a1", 200_000, (before, start, end, after))
        body = {k: v for k, v in self.body.items() if k != "question"} | {
            "mode": "recap_recent", "cutoff_ms": 140_000,
        }
        self.assertEqual(eligible_passages(parse_help_request(body, self.packages)), (start, end))
        body["mode"] = "recap_story"
        self.assertEqual(
            eligible_passages(parse_help_request(body, self.packages)), (before, start, end)
        )

    def test_u_s05_citations_resolve_metadata_from_the_supplied_excerpts(self):
        self.assertEqual(
            resolve_quotations(self.evidence(), (
                Quotation("p2", "warned the village"),
                Quotation("p1", "Mara went ashore."),
                Quotation("p2", "She warned"),
            )),
            (self.last, self.first),
        )

    def test_u_s05_missing_forged_and_omitted_quotations_are_rejected(self):
        for quotations in (
            (),
            (Quotation("p1", " "),),
            (Quotation("p1", "Mara found the captain's map."),),
            (Quotation("p1", "mara went ashore."),),
            (Quotation("p3", self.future.text),),
            (Quotation("unknown", self.last.text),),
            (Quotation("p1", self.first.text), Quotation("p3", self.future.text)),
        ):
            with self.subTest(quotations=quotations), self.assertRaises(ValueError):
                resolve_quotations(self.evidence(), quotations)
        with self.assertRaises(ValueError):
            resolve_quotations((self.first,), (Quotation("p2", self.last.text),))

    def test_response_language_detection_and_validation(self):
        from service.help_contract import detect_response_language

        self.assertEqual(detect_response_language("What does carbuncle mean? Answer in Hindi"), "hi")
        self.assertEqual(detect_response_language("Explain this in Spanish"), "es")
        self.assertEqual(detect_response_language("हिंदी में बताओ"), "hi")
        self.assertIsNone(detect_response_language("Who is Peterson?"))

        req = parse_help_request(
            self.body | {"question": "What does carbuncle mean in Hindi?"},
            self.packages,
        )
        self.assertEqual(req.response_language, "hi")

        explicit = parse_help_request(
            self.body | {"question": "Who is Peterson?", "response_language": "fr"},
            self.packages,
        )
        self.assertEqual(explicit.response_language, "fr")

        self.assert_status(self.body | {"response_language": "klingon"}, 422)
