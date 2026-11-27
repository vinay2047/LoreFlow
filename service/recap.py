"""Select previously reviewed story events for a specific recording edition."""

from dataclasses import dataclass

from service.answers import CheckedItem
from service.content import read_json, require
from service.help_contract import RECENT, Quotation


@dataclass(frozen=True)
class ReviewedEvent:
    item: CheckedItem
    end_ms: int
    role: str | None


def load_reviewed_recaps(root, library):
    recaps = {}
    for identity, loaded in library.items():
        book, version = identity
        path = root / book / f"{version}.json"
        if not path.is_file():
            continue
        document = read_json(path)
        require(isinstance(document, dict) and set(document) == {"manifest_fingerprint", "events"}
                and isinstance(document["manifest_fingerprint"], str) and isinstance(document["events"], list),
                f"Invalid recap document in {path}")
        package = loaded.package
        if document["manifest_fingerprint"] != package.manifest_fingerprint:
            continue

        passages = {p.passage_id: p for p in package.passages}
        events = []
        previous_end = -1
        texts = set()
        for event in document["events"]:
            require(isinstance(event, dict) and {"text", "source_ids"} <= set(event)
                    and set(event) <= {"text", "source_ids", "role"}, f"Invalid recap event in {path}")
            text = event["text"]
            ids = event["source_ids"]
            role = event.get("role")
            require(role in (None, "setup", "turn"), f"Invalid recap event role in {path}")
            require(isinstance(text, str) and text == " ".join(text.split())
                    and 1 <= len(text.split()) <= 15 and len(text) <= 180,
                    f"Invalid recap text in {path}")
            require(isinstance(ids, list) and 1 <= len(ids) <= 5
                    and all(isinstance(value, str) and value in passages for value in ids)
                    and len(set(ids)) == len(ids), f"Invalid recap evidence in {path}")
            sources = tuple(passages[source_id] for source_id in ids)
            end = max(p.end_ms for p in sources)
            require(end > previous_end and text.casefold() not in texts,
                    f"Duplicate or unordered recap event in {path}")
            texts.add(text.casefold())
            previous_end = end
            quotes = tuple(Quotation(p.passage_id, p.text) for p in sources)
            events.append(ReviewedEvent(CheckedItem(text, quotes, sources), end, role))
        recaps[identity] = tuple(events)
    return recaps


def reviewed_points(events, request):
    earliest = max(0, request.cutoff_ms - 60_000) if request.mode == RECENT else 0
    eligible = [event for event in events if event.end_ms <= request.cutoff_ms
                and all(p.end_ms >= earliest for p in event.item.sources)]
    if request.mode == RECENT:
        return tuple(event.item for event in eligible[-2:])
    if len(eligible) <= 3:
        return tuple(event.item for event in eligible)

    last = eligible[-1]
    first = next((event for event in eligible[:-2] if event.role == "setup"), eligible[0])
    between = eligible[eligible.index(first) + 1:-1]
    middle = next((event for event in reversed(between) if event.role == "turn"), None)
    if middle is None:
        midpoint = (first.end_ms + last.end_ms) // 2
        middle = min(between, key=lambda event: abs(event.end_ms - midpoint))
    return first.item, middle.item, last.item
