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

SUPPORTED_LANGUAGES: dict[str, str] = {
    "en": "English",
    "hi": "Hindi",
    "es": "Spanish",
    "fr": "French",
    "de": "German",
    "ta": "Tamil",
    "te": "Telugu",
    "bn": "Bengali",
    "mr": "Marathi",
    "gu": "Gujarati",
    "kn": "Kannada",
    "ml": "Malayalam",
    "pa": "Punjabi",
    "ur": "Urdu",
    "it": "Italian",
    "pt": "Portuguese",
    "ja": "Japanese",
    "ko": "Korean",
    "zh": "Chinese",
    "ar": "Arabic",
    "ru": "Russian",
}
_LANGUAGE_ALIASES: dict[str, str] = {
    **{name.casefold(): code for code, name in SUPPORTED_LANGUAGES.items()},
    "हिन्दी": "hi",
    "हिंदी": "hi",
    "español": "es",
    "français": "fr",
    "deutsch": "de",
    "தமிழ்": "ta",
    "বাংলা": "bn",
    "日本語": "ja",
}
_LANGUAGE_NAMES_PATTERN = "|".join(
    sorted((re.escape(k) for k in _LANGUAGE_ALIASES), key=len, reverse=True)
)
_LANGUAGE_REQUEST = re.compile(
    rf"(?:\b(?:in|into|to)\s+|(?:answer|explain|reply|translate|respond)\s+(?:in|to)\s+)"
    rf"({_LANGUAGE_NAMES_PATTERN})\b"
    rf"|\b({_LANGUAGE_NAMES_PATTERN})\s+(?:mein|me)\b",
    re.IGNORECASE,
)


def detect_response_language(question: str | None) -> str | None:
    """Detect an explicit non-English target language requested in question text."""
    if not question:
        return None
    if match := _LANGUAGE_REQUEST.search(question):
        token = (match.group(1) or match.group(2) or "").casefold()
        if code := _LANGUAGE_ALIASES.get(token):
            return code
    if re.search(r"[\u0900-\u097F]", question):
        return "hi"
    if re.search(r"[\u0B80-\u0BFF]", question):
        return "ta"
    if re.search(r"[\u0980-\u09FF]", question):
        return "bn"
    return None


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
    graph_entities: tuple[str, ...] = ()
    response_language: str = "en"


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
    graph_entities: tuple[str, ...] = ()
    response_language = "en"
    if "response_language" in body:
        raw_lang = body["response_language"]
        if not isinstance(raw_lang, str) or raw_lang.strip().lower() not in SUPPORTED_LANGUAGES:
            raise HelpRequestError(422, "Invalid response_language")
        response_language = raw_lang.strip().lower()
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
        if "graph_entities" in body:
            raw_entities = body["graph_entities"]
            if (
                not isinstance(raw_entities, list)
                or not 1 <= len(raw_entities) <= 2
                or not all(isinstance(e, str) and 1 <= len(e.strip()) <= 120 for e in raw_entities)
            ):
                raise HelpRequestError(422, "Invalid graph_entities")
            graph_entities = tuple(e.strip() for e in raw_entities)
        if response_language == "en":
            response_language = detect_response_language(question) or "en"
    elif "question" in body or "clarification" in body or "graph_entities" in body:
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
        graph_entities=graph_entities,
        response_language=response_language,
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
