"""Deterministic rules for the versioned help endpoint."""

import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass

QUESTION = "question"
RECENT = "recap_recent"
STORY = "recap_story"
SEEK_RELATIVE = "seek_relative"
SAVE_CURRENT = "save_current"
MAX_SEEK_SECONDS = 86_400
BOOK_SCOPE = re.compile(r"^(?:in|from|according to)\s+(.+)$", re.IGNORECASE)
SCOPE_BOUNDARY = re.compile(r"[,;:]|\s+(?=(?:what|who|where|when|why|how|which)\b)", re.IGNORECASE)


def book_title_key(title: str) -> str:
    name = " ".join(title.casefold().strip(" \t\"'‘’“”").replace("’", "'").split())
    return name.removeprefix("the adventure of ").removeprefix("the ")


def question_book_scopes(question: str | None) -> tuple[str, ...]:
    match = BOOK_SCOPE.match(question) if question else None
    if not match:
        return ()
    text = match[1]
    ends = [boundary.start() for boundary in SCOPE_BOUNDARY.finditer(text)]
    return tuple(book_title_key(text[:end]) for end in reversed([*ends, len(text)]))


@dataclass(frozen=True)
class Passage:
    passage_id: str
    chapter_id: str
    start_ms: int
    end_ms: int
    text: str


@dataclass(frozen=True)
class ContentPackage:
    manifest_fingerprint: str
    duration_ms: int
    passages: tuple[Passage, ...]


class HelpRequestError(ValueError):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status


@dataclass(frozen=True)
class HelpRequest:
    request_id: str
    book_id: str
    package_version: str
    manifest_fingerprint: str
    cutoff_ms: int
    mode: str
    question: str | None
    clarification: str | None
    package: ContentPackage
    voice: bool = False


def parse_help_request(
    body: object, packages: Mapping[tuple[str, str], ContentPackage]
) -> HelpRequest:
    if not isinstance(body, dict):
        raise HelpRequestError(422, "Expected a JSON object")

    for field in ("request_id", "book_id", "package_version", "manifest_fingerprint"):
        value = body.get(field)
        if not isinstance(value, str) or not value.strip():
            raise HelpRequestError(422, f"Invalid {field}")

    cutoff = body.get("cutoff_ms")
    if type(cutoff) is not int or cutoff < 0:
        raise HelpRequestError(422, "Invalid cutoff_ms")

    mode = body.get("mode")
    if mode not in (QUESTION, RECENT, STORY):
        raise HelpRequestError(422, "Invalid mode")

    voice = body.get("voice", False)
    if type(voice) is not bool or (voice and (mode != QUESTION or "clarification" in body)):
        raise HelpRequestError(422, "Invalid voice request")

    question = clarification = None
    if mode == QUESTION:
        question = body.get("question")
        if not isinstance(question, str):
            raise HelpRequestError(422, "Invalid question")
        question = question.strip()
        if not 1 <= len(question) <= 1000:
            raise HelpRequestError(422, "Invalid question")
        if "clarification" in body:
            clarification = body["clarification"]
            if (
                not isinstance(clarification, str)
                or not clarification.strip()
                or len(clarification) > 120
            ):
                raise HelpRequestError(422, "Invalid clarification")
    elif "question" in body or "clarification" in body:
        raise HelpRequestError(422, "Unexpected question or clarification")

    package = packages.get((body["book_id"], body["package_version"]))
    if package is None or package.manifest_fingerprint != body["manifest_fingerprint"]:
        raise HelpRequestError(409, "Content package mismatch")
    if cutoff > package.duration_ms:
        raise HelpRequestError(422, "Invalid cutoff_ms")

    return HelpRequest(
        request_id=body["request_id"],
        book_id=body["book_id"],
        package_version=body["package_version"],
        manifest_fingerprint=body["manifest_fingerprint"],
        cutoff_ms=cutoff,
        mode=mode,
        question=question,
        clarification=clarification,
        package=package,
        voice=voice,
    )


def eligible_passages(request: HelpRequest) -> tuple[Passage, ...]:
    """Filter the exact package resolved at request validation, before ranking."""
    earliest_end = max(0, request.cutoff_ms - 60_000) if request.mode == RECENT else 0
    return tuple(
        passage
        for passage in request.package.passages
        if earliest_end <= passage.end_ms <= request.cutoff_ms
    )


@dataclass(frozen=True)
class Quotation:
    passage_id: str
    text: str


def resolve_quotations(
    evidence: Sequence[Passage], quotations: Sequence[Quotation]
) -> tuple[Passage, ...]:
    """Resolve exact quotations from the supplied excerpts before claim verification."""
    if not quotations:
        raise ValueError("A claim requires at least one quotation")

    by_id = {passage.passage_id: passage for passage in evidence}
    resolved = {}
    for quote in quotations:
        passage = by_id.get(quote.passage_id)
        if passage is None or not quote.text.strip() or quote.text not in passage.text:
            raise ValueError("Quotation is missing from the supplied evidence")
        resolved[passage.passage_id] = passage
    return tuple(resolved.values())
