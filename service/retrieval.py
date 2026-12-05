"""Cutoff-scoped ranking and evidence assembly for the help service."""

import math
import re
from collections import Counter, defaultdict
from collections.abc import Sequence
from dataclasses import dataclass

import numpy as np

from service.help_contract import QUESTION, RECENT, HelpRequest, Passage, eligible_passages

SOURCE_BUDGET = 6000
BROAD_SOURCE_BUDGET = 12000
RANK_LIMIT = 20
QUESTION_HIT_LIMIT = 5
SCENE_WINDOW_MS = 90_000
SCENE_CONTEXT_LIMIT = 8
# Just below the contribution of a top match in both ranked lists.
SCENE_RECENCY_WEIGHT = 0.029
FILLERS = frozenset(
    "a an and are can could did do does for how i in is it me of on please "
    "tell that the this to was were what when where which who why with would you "
    "he she they him her them his their its we us our my your s t d".split()
)
DEICTIC = re.compile(
    r"\b(?:he|she|they|that|this|it|him|her|them|his|its|their|here|there|"
    r"now|just now|recently)\b"
)
QUESTION_START = re.compile(
    r"^(?:who|whose|how|what|why|when|where|which|did|does|is|was|were|has|have|"
    r"could|would|describe|explain|compare|identify|name)\b"
)
AGREEMENT_CONDITION = re.compile(
    r"\b(?:what|which) (?:conditions?|requirements?|prerequisites?|stipulations?) "
    r"(?:did|does|had|was|were)\b[^.!?]*\b(?:set|impos(?:e|es|ed)|lay|laid|"
    r"plac(?:e|es|ed)|requir(?:e|es|ed))\b",
    re.IGNORECASE,
)
WORDS = re.compile(r"[^\W_]+", re.UNICODE)
BROAD_QUESTION = re.compile(
    r"\b(?:list|name|enumerate|summarize|overview|who are|what are)\b[^?.!]*\b"
    r"(?:all|every|each|main|major|key|important|characters?|people|persons?|suspects?|"
    r"witnesses?|places?|locations?|events?|clues?|themes?|so far)\b|"
    r"\b(?:all|every)\s+(?:the\s+)?(?:characters?|people|persons?|suspects?|witnesses?|"
    r"places?|locations?|events?|clues?|items?|objects?|themes?)\b|"
    r"\b(?:characters?|cast|suspects?|locations?|events?|themes?)\s+(?:in|of|from)\s+"
    r"(?:the\s+)?(?:story|book|tale|case|chapter)\b",
    re.IGNORECASE,
)


def is_broad_question(question: str | None) -> bool:
    """Return True when the question asks for a story-wide list or overview."""
    return bool(question and BROAD_QUESTION.search(question))


def tokens(text: str) -> list[str]:
    return WORDS.findall(text.casefold())


@dataclass(frozen=True)
class SearchIndex:
    rows: dict[str, int]
    vectors: np.ndarray
    terms: dict[str, Counter[str]]
    lengths: dict[str, int]

    @classmethod
    def from_passages(cls, passages: Sequence[Passage], vectors: np.ndarray):
        rows = {p.passage_id: number for number, p in enumerate(passages)}
        terms = {p.passage_id: Counter(tokens(p.text)) for p in passages}
        return cls(rows, vectors, terms, {key: counts.total() for key, counts in terms.items()})

    def keyword(self, query: str, candidates: Sequence[Passage]) -> tuple[Passage, ...]:
        query_terms = sorted(set(tokens(query)) - FILLERS)
        if not candidates or not query_terms:
            return ()
        ids = [p.passage_id for p in candidates]
        average = sum(self.lengths[key] for key in ids) / len(ids)
        if average == 0:
            return ()
        scores = defaultdict(float)
        for term in query_terms:
            matches = [(key, self.terms[key][term]) for key in ids if term in self.terms[key]]
            weight = math.log1p((len(ids) - len(matches) + 0.5) / (len(matches) + 0.5))
            for key, frequency in matches:
                length_penalty = 1.2 * (0.25 + 0.75 * self.lengths[key] / average)
                scores[key] += weight * 2.2 * frequency / (frequency + length_penalty)
        return _rank((p for p in candidates if p.passage_id in scores), scores)[:RANK_LIMIT]

    def semantic(self, vector: np.ndarray, candidates: Sequence[Passage]) -> tuple[Passage, ...]:
        if not candidates:
            return ()
        ids = [p.passage_id for p in candidates]
        similarities = self.vectors[[self.rows[key] for key in ids]] @ vector
        return _rank(candidates, dict(zip(ids, similarities, strict=True)))[:RANK_LIMIT]


def story_key(passage: Passage) -> tuple[int, str]:
    return passage.start_ms, passage.passage_id


def _rank(passages, scores) -> tuple[Passage, ...]:
    return tuple(sorted(passages, key=lambda p: (-scores[p.passage_id], *story_key(p))))


def fuse(
    *rankings: Sequence[Passage], scene: tuple[str, int] | None = None,
) -> tuple[Passage, ...]:
    scores = defaultdict(float)
    passages = {}
    for ranking in rankings:
        for rank, passage in enumerate(ranking, 1):
            scores[passage.passage_id] += 1 / (60 + rank)
            passages[passage.passage_id] = passage
    if scene:
        chapter, cutoff = scene
        for passage in passages.values():
            age = cutoff - passage.end_ms
            if passage.chapter_id == chapter and 0 <= age < SCENE_WINDOW_MS:
                scores[passage.passage_id] += SCENE_RECENCY_WEIGHT * (1 - age / SCENE_WINDOW_MS)
    return _rank(passages.values(), scores)


class Evidence:
    def __init__(self, budget: int):
        self.remaining = budget
        self.selected: dict[str, Passage] = {}

    def add(self, passage: Passage, limit: int | None = None) -> bool:
        length = len(passage.text)
        if passage.passage_id in self.selected or length > self.remaining:
            return False
        if limit is not None and length > limit:
            return False
        self.selected[passage.passage_id] = passage
        self.remaining -= length
        return True

    def in_story_order(self) -> tuple[Passage, ...]:
        return tuple(sorted(self.selected.values(), key=story_key))


def _pack_question(
    query: str, candidates: Sequence[Passage], ranked: Sequence[Passage],
    budget: int, scene: tuple[str, int] | None,
    graph_passages: Sequence[Passage] = (),
) -> tuple[Passage, ...]:
    evidence = Evidence(budget)
    for passage in graph_passages:
        evidence.add(passage)
    if scene or DEICTIC.search(query.casefold()):
        for passage in reversed(candidates[-2:]):
            evidence.add(passage)

    hits = []
    for passage in ranked:
        if evidence.add(passage):
            hits.append(passage)
            if len(hits) == QUESTION_HIT_LIMIT:
                break

    positions = {p.passage_id: index for index, p in enumerate(candidates)}
    for passage in hits:
        position = positions[passage.passage_id]
        # A reply or a second detail can follow the sentence that matched.
        for neighbor in (position - 1, position + 1, position + 2):
            if 0 <= neighbor < len(candidates):
                candidate = candidates[neighbor]
                if candidate.chapter_id == passage.chapter_id:
                    evidence.add(candidate)
    # Terse replies often need the question or speaker from the same exchange.
    # Spend only remaining space after ranked hits and their neighbors.
    if scene:
        chapter, cutoff = scene
        for passage in reversed(candidates[-SCENE_CONTEXT_LIMIT:-2]):
            if passage.chapter_id != chapter or cutoff - passage.end_ms > SCENE_WINDOW_MS:
                break
            evidence.add(passage)
    return evidence.in_story_order()


def _pack_broad_question(
    candidates: Sequence[Passage], ranked: Sequence[Passage], budget: int,
) -> tuple[Passage, ...]:
    """Pack top ranked hits plus evenly spaced story-wide windows within budget."""
    evidence = Evidence(budget)
    for passage in ranked[:QUESTION_HIT_LIMIT]:
        evidence.add(passage)
    for passage in reversed(candidates[-2:]):
        evidence.add(passage)

    # Sample evenly across the eligible prefix, taking each anchor and its next line.
    if len(candidates) <= 24:
        for passage in candidates:
            evidence.add(passage)
        return evidence.in_story_order()

    window_count = 14
    step = len(candidates) / window_count
    for index in range(window_count):
        pos = min(len(candidates) - 1, int((index + 0.5) * step))
        anchor = candidates[pos]
        evidence.add(anchor)
        if pos + 1 < len(candidates) and candidates[pos + 1].chapter_id == anchor.chapter_id:
            evidence.add(candidates[pos + 1])

    for passage in ranked[QUESTION_HIT_LIMIT:]:
        evidence.add(passage)
    return evidence.in_story_order()


def _recap(candidates: Sequence[Passage], budget: int, *, recent: bool) -> tuple[Passage, ...]:
    if sum(len(p.text) for p in candidates) <= budget:
        return tuple(candidates)
    evidence = Evidence(budget)
    if recent:
        for passage in reversed(candidates):
            evidence.add(passage)
        return evidence.in_story_order()

    def pack(passages, limit):
        for passage in passages:
            if evidence.add(passage, limit):
                limit -= len(passage.text)
            elif passage.passage_id not in evidence.selected:
                break

    pack(candidates, budget // 4)
    pack(reversed(candidates), budget // 2)
    middle = [p for p in candidates if p.passage_id not in evidence.selected]
    _sample_middle(evidence, middle)
    return evidence.in_story_order()


def _sample_middle(evidence: Evidence, middle: list[Passage]) -> None:
    lengths = [len(p.text) for p in middle]
    if not lengths or not evidence.remaining:
        return
    count = min(len(lengths), max(1, evidence.remaining * len(lengths) // sum(lengths)))
    for index in range(count):
        evidence.add(middle[(2 * index + 1) * len(middle) // (2 * count)])
    for passage in middle:
        evidence.add(passage)


def select_evidence(
    request: HelpRequest, index: SearchIndex, embed_query, *,
    budget: int = SOURCE_BUDGET, keyword_only: bool = False,
    graph=None,
) -> tuple[Passage, ...]:
    candidates = sorted(eligible_passages(request), key=story_key)
    if request.mode != QUESTION:
        return _recap(candidates, budget, recent=request.mode == RECENT)
    if not candidates:
        return ()
    query = request.question
    if request.clarification:
        query = f"{query} {request.clarification}"
    scene = None
    if (
        len(candidates) >= 2
        and candidates[-2].chapter_id == candidates[-1].chapter_id
        and request.cutoff_ms - candidates[-1].end_ms <= 20_000
        and (request.question.endswith("?") or QUESTION_START.search(query.casefold()))
    ):
        scene = candidates[-1].chapter_id, request.cutoff_ms
    rank_query = (f"{query} requirement terms essential necessary stipulation"
                  if AGREEMENT_CONDITION.search(query) else query)
    keyword = index.keyword(rank_query, candidates)
    semantic = () if keyword_only else index.semantic(embed_query(rank_query), candidates)
    ranked = fuse(keyword, semantic, scene=scene)
    # Keep the best semantic match when a strong lexical or recency signal
    # would otherwise fill every slot with passages about a different scene.
    if semantic and semantic[0] not in ranked[:QUESTION_HIT_LIMIT]:
        first_slots = ranked[:QUESTION_HIT_LIMIT - 1]
        remaining = ranked[QUESTION_HIT_LIMIT - 1:]
        ranked = (*first_slots, semantic[0], *(p for p in remaining if p != semantic[0]))
    graph_passages = (
        graph.select_passages(
            request.question, request.cutoff_ms, request.package,
            graph_entities=request.graph_entities,
        )
        if graph is not None
        else ()
    )
    if is_broad_question(request.question):
        broad_budget = BROAD_SOURCE_BUDGET if budget == SOURCE_BUDGET else budget
        return _pack_broad_question(candidates, ranked, broad_budget)
    return _pack_question(query, candidates, ranked, budget, scene, graph_passages=graph_passages)
