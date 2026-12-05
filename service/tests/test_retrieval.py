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

    def test_scene_recency_boost_stays_in_its_chapter_and_window(self):
        old = passage(0, "An earlier event.", "closing")
        other = passage(99, "Another chapter.", "opening")
        recent = passage(100, "A current event.", "closing")
        rank = [old, other, recent]
        self.assertEqual(fuse(rank), (old, other, recent))
        self.assertEqual(fuse(rank, scene=("closing", 101_000)), (recent, old, other))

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
        second_after = passage(4, "The letter was a forgery.")
        next_chapter = passage(5, "She boarded the train.", "next")
        rows = [before, first, hit, after, second_after, next_chapter]
        vectors = [[0, 1]] * len(rows)
        self.assertEqual(self.select(rows, vectors, 6000, "mara", keyword_only=True),
                         (first, hit, after, second_after))
        self.assertEqual(self.select(rows, vectors, 4999, "mara", keyword_only=True),
                         (first, hit, after))
        self.assertEqual(self.select(rows, vectors, 4000, "mara", keyword_only=True,
                                     budget=len(hit.text)), (hit,))
        self.assertEqual(self.select(rows, vectors, 4000, "mara", keyword_only=True,
                                     budget=len(hit.text) + len(first.text)), (first, hit))
        self.assertEqual(self.select(rows, vectors, 4000, "beginning", keyword_only=True),
                         (first, hit, after))

    def test_scene_dialogue_keeps_the_referent_and_complete_reveal(self):
        rows = [
            passage(0, "An old passerby was introduced.", "opening"),
            passage(45, "A stranger fell silent.", "closing"),
            passage(46, "The stranger gave a false name.", "closing"),
            passage(48, "She asked him for his true name.", "closing"),
            passage(49, "He finally admitted his name was Rafe.", "closing"),
            passage(50, "Rafe left the village the next morning.", "closing"),
        ]
        vectors = [[1, 0], [0, 1], [0, 1], [0, 1], [0, 1], [1, 0]]
        early = self.select(rows, vectors, 49_999, "What identity was revealed?")
        self.assertIn(rows[3], early)
        self.assertNotIn(rows[4], early)
        after = self.select(rows, vectors, 50_000, "What identity was revealed?")
        self.assertTrue(set(rows[1:5]).issubset(after))
        self.assertNotIn(rows[5], after)

    def test_scene_context_uses_remaining_budget_without_keyword_matches(self):
        rows = [passage(i, f"Utterance {i}.") for i in range(15)]
        vectors = [[1, 0]] * len(rows)
        for question in ("Why did the glass crack?", "Explain the broken glass",
                         "At the end, why did the glass crack?"):
            with self.subTest(question=question):
                excerpts = self.select(rows, vectors, 14_000, question,
                                       keyword_only=True, budget=50)
                self.assertEqual(excerpts, tuple(rows[11:14]))
                self.assertLessEqual(sum(len(row.text) for row in excerpts), 50)

    def test_best_semantic_match_survives_four_stronger_fused_hits(self):
        paraphrase = passage(0, "A wave of fever swept through the camp.", "opening")
        lexical = [passage(i, "Malaria was a concern.", f"c{i}") for i in range(1, 7)]
        rows = [paraphrase, *lexical]
        vectors = [[1, 0]] + [[0.5, 0.5]] * len(lexical)
        excerpts = self.select(rows, vectors, 7000, "malaria")
        self.assertEqual(excerpts, (paraphrase, *lexical[:4]))
        self.assertEqual(self.select(rows, vectors, 7000, "malaria", keyword_only=True),
                         tuple(lexical[:5]))

    def test_questions_about_set_conditions_find_indirect_wording(self):
        unrelated = passage(0, "Rafe visited the office.", "opening")
        requirement = passage(3, "Confidentiality is essential.", "agreement")
        offer = passage(7, "Rafe offered fifty coins for the job.", "pay")
        future = passage(8, "Travel was necessary for the commission.", "pay")
        rows = [unrelated, requirement, offer, future]
        vectors = [[1, 0]] * len(rows)
        question = "What condition did Rafe set for taking the job?"
        for keyword_only in (False, True):
            with self.subTest(keyword_only=keyword_only):
                actual = self.select(rows, vectors, 8000, question, keyword_only=keyword_only)
                self.assertIn(requirement, actual)
                self.assertNotIn(future, actual)
        physical = self.select(rows, vectors, 8000, "In what condition was Rafe found?",
                               keyword_only=True)
        self.assertNotIn(requirement, physical)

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

    def test_broad_question_samples_across_eligible_story_and_respects_cutoff(self):
        from service.retrieval import is_broad_question

        self.assertTrue(is_broad_question("Can you please list all the characters in the story?"))
        self.assertTrue(is_broad_question("Who are the main characters so far?"))
        self.assertFalse(is_broad_question("Who is Peterson?"))
        self.assertFalse(is_broad_question("What does apprehensive mean?"))

        rows = [passage(i, f"Sentence {i} " + ("x" * 180)) for i in range(60)]
        vectors = [[0, 1]] * len(rows)
        selected = self.select(
            rows,
            vectors,
            50_000,
            "Can you please list all the characters in the story?",
        )
        self.assertTrue(all(p.end_ms <= 50_000 for p in selected))
        self.assertTrue(any(p in selected for p in rows[:10]))
        self.assertTrue(any(p in selected for p in rows[20:35]))
        self.assertTrue(any(p in selected for p in rows[45:50]))
        self.assertEqual(selected, tuple(sorted(selected, key=lambda p: p.start_ms)))
