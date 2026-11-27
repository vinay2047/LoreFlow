import unittest

import numpy as np

from service.help_contract import ContentPackage, Passage, parse_help_request
from service.retrieval import SearchIndex, fuse, select_evidence


def passage(number, text, chapter="c1"):
    return Passage(f"p{number:02d}", chapter, number * 1000, (number + 1) * 1000, text)


class RetrievalTest(unittest.TestCase):
    def select(self, passages, vector_rows, cutoff, question=None, *,
               mode="question", budget=6000, keyword_only=False):
        body = dict(request_id="r", book_id="a", package_version="1",
                    manifest_fingerprint="hash", cutoff_ms=cutoff, mode=mode)
        if question is not None:
            body["question"] = question
        request = parse_help_request(body, {
            ("a", "1"): ContentPackage("hash", 180_000, tuple(passages)),
            ("b", "1"): ContentPackage("hash", 180_000, (passage(0, "Captain Mara"),)),
        })
        index = SearchIndex.from_passages(passages, np.asarray(vector_rows, dtype=np.float32))
        return select_evidence(
            request, index, lambda text: np.array([1, 0], dtype=np.float32),
            budget=budget, keyword_only=keyword_only,
        )

    def test_casefold_paraphrase_no_lexical_match_and_future_exclusion(self):
        earlier = passage(0, "An abandoned mooring.")
        matching = passage(1, "A squall had scattered the fishing boats.", "c2")
        future = passage(2, "Mara says the storm destroyed every boat.", "c3")
        rows = [[0, 1], [0.8, 0.6], [1, 0]]
        excerpts = self.select([earlier, matching, future], rows, 2000, "MARA storm damage",
                               budget=len(matching.text))
        self.assertEqual(excerpts, (matching,))
        self.assertEqual(self.select([earlier, matching, future], rows, 2000, "MARA storm damage",
                                     keyword_only=True), ())
        self.assertEqual(self.select([earlier, matching, future], rows, 3000, "mArA",
                                     keyword_only=True), (future,))

    def test_eligible_only_bm25_statistics_change_ranking(self):
        alpha = passage(0, "alpha filler")
        beta = passage(1, "beta beta")
        later = [passage(i, "beta beta") for i in range(2, 26)]
        index = SearchIndex.from_passages([alpha, beta, *later], np.zeros((26, 2)))
        self.assertEqual(index.keyword("Alpha beta", [alpha, beta]), (beta, alpha))
        self.assertEqual(index.keyword("Alpha beta", [alpha, beta, *later])[0], alpha)
        self.assertEqual(index.keyword("What is it?", [alpha, beta]), ())

    def test_rank_caps_and_ties_by_time_then_id(self):
        rows = [Passage(f"x{i:02d}", "same", 0, 5, "Mara") for i in reversed(range(25))]
        index = SearchIndex.from_passages(rows, np.ones((25, 2)))
        expected = tuple(reversed(rows))[:20]
        self.assertEqual(index.keyword("mara", rows), expected)
        self.assertEqual(index.semantic(np.array([1, 0]), rows), expected)

    def test_fusion_arithmetic(self):
        a, b, c, d = [passage(i, "word") for i in range(4)]
        # b and c receive the same total, so their source times break the tie.
        self.assertEqual(fuse([a, b, c], [d, c, b]), (b, c, a, d))

    def test_deictic_reservation_uses_two_last_complete_sentences(self):
        rows = [passage(i, f"utterance {i}", f"c{i}") for i in range(12)]
        excerpts = self.select(rows, [[1, 0]] * 12, 11_500, "Who is he?")
        self.assertEqual(excerpts, (*rows[:5], rows[9], rows[10]))
        self.assertEqual(self.select(rows, [[1, 0]] * 12, 11_500, "Name the captain"),
                         tuple(rows[:5]))

    def test_preceding_neighbor_preference_story_order_and_whole_budget(self):
        before = passage(0, "Previous chapter.", "other")
        first = passage(1, "The beginning of this chapter.")
        hit = passage(2, "Mara showed the letter.")
        after = passage(3, "The sun came out.")
        rows = [before, first, hit, after]
        vectors = [[0, 1]] * len(rows)
        self.assertEqual(self.select(rows, vectors, 4000, "mara", keyword_only=True),
                         (first, hit))
        self.assertEqual(self.select(rows, vectors, 4000, "mara", keyword_only=True,
                                     budget=len(hit.text)), (hit,))
        self.assertEqual(self.select(rows, vectors, 4000, "beginning", keyword_only=True),
                         (first, hit))

    def test_story_recap_samples_opening_middle_recent_and_all_of_small_prefix(self):
        rows = [passage(i, "x" * 200) for i in range(70)]
        vectors = [[0, 1]] * len(rows)
        all_story = self.select(rows, vectors, 70_000, mode="recap_story")
        self.assertEqual(len(all_story), 30)
        self.assertEqual(all_story[:7], tuple(rows[:7]))
        self.assertEqual(all_story[-15:], tuple(rows[-15:]))
        self.assertTrue(any(row in all_story for row in rows[25:45]))
        self.assertEqual(all_story, tuple(sorted(all_story, key=lambda p: p.start_ms)))
        self.assertEqual(self.select(rows, vectors, 5000, mode="recap_story"), tuple(rows[:5]))
        self.assertEqual(self.select(rows, vectors, 70_000, mode="recap_recent"), tuple(rows[-30:]))
