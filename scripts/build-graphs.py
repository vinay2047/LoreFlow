"""Build validated temporal character graphs for content/generated packages."""

import asyncio
import json
import os
from pathlib import Path

import httpx

from service.content import load_library
from service.gemini import BASE_URL, Gemini
from service.graph import load_character_graphs

GRAPH_SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "required": ["nodes", "aliases", "edges"],
    "properties": {
        "nodes": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "required": ["node_id", "canonical_name", "kind", "first_passage_id"],
                "properties": {
                    "node_id": {"type": "string"},
                    "canonical_name": {"type": "string"},
                    "kind": {"type": "string", "enum": ["person", "house", "role", "place"]},
                    "first_passage_id": {"type": "string"},
                },
            },
        },
        "aliases": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "required": ["node_id", "surface_form", "revealed_passage_id"],
                "properties": {
                    "node_id": {"type": "string"},
                    "surface_form": {"type": "string"},
                    "revealed_passage_id": {"type": "string"},
                },
            },
        },
        "edges": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "required": ["edge_id", "from_id", "to_id", "relation", "passage_id", "verbatim"],
                "properties": {
                    "edge_id": {"type": "string"},
                    "from_id": {"type": "string"},
                    "to_id": {"type": "string"},
                    "relation": {"type": "string"},
                    "passage_id": {"type": "string"},
                    "verbatim": {"type": "string"},
                },
            },
        },
    },
}

EXTRACT_PROMPT = (
    "Extract the main character and entity relationship graph from this story transcript. "
    "Output JSON with nodes, aliases, and edges. "
    "Use concise canonical_name values (e.g. 'Sherlock Holmes', 'John Watson', 'Henry Baker'). "
    "For each node, set first_passage_id to the earliest passage_id where they appear. "
    "For aliases (such as surnames, titles, or later-revealed identities), set revealed_passage_id to the "
    "passage_id where that alias is used or revealed. "
    "For each edge, use a short 1-3 word relation label (e.g. 'friends', 'employer', 'suspect', 'brother', "
    "'stole from', 'client'), cite the exact passage_id where that connection is established, and copy "
    "an exact verbatim substring from that passage's text."
)


def _load_env(path: Path) -> None:
    if not path.is_file():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            key, value = line.split("=", 1)
            os.environ.setdefault(key.strip(), value.strip())


async def build_all() -> None:
    root = Path(__file__).resolve().parent.parent
    _load_env(root / ".env")
    key = os.environ.get("GEMINI_API_KEY", "").strip()
    if not key:
        raise SystemExit("GEMINI_API_KEY is required")

    revision = os.environ["LOREFLOW_ENCODER_REVISION"]
    package_root = Path(os.environ.get("LOREFLOW_PACKAGE_ROOT", root / "content" / "generated"))
    graph_root = Path(os.environ.get("LOREFLOW_GRAPH_ROOT", root / "content" / "graphs"))
    library = load_library(package_root, revision)

    async with httpx.AsyncClient(
        base_url=BASE_URL, headers={"x-goog-api-key": key}, trust_env=False,
    ) as client:
        model = Gemini(
            client,
            model="gemini-3.5-flash-lite",
            fallback_models=("gemini-3.1-flash-lite", "gemini-2.5-flash-lite"),
        )
        for (book_id, version), loaded in library.items():
            out_path = graph_root / book_id / f"{version}.json"
            if out_path.is_file():
                print(f"Skipping existing {out_path}")
                continue
            passages = loaded.package.passages
            by_id = {p.passage_id: p for p in passages}
            transcript_data = {
                "title": loaded.title,
                "passages": [{"passage_id": p.passage_id, "text": p.text} for p in passages],
            }
            raw = await model.chat(EXTRACT_PROMPT, transcript_data, GRAPH_SCHEMA, 4096, 180.0)
            extracted = json.loads(raw)

            nodes = []
            node_ids = set()
            for node in extracted.get("nodes", []):
                pid = node.get("first_passage_id", "")
                nid = node.get("node_id", "").strip()
                if pid in by_id and nid and nid not in node_ids:
                    node_ids.add(nid)
                    nodes.append({
                        "node_id": nid,
                        "canonical_name": node["canonical_name"].strip(),
                        "kind": node["kind"],
                        "first_seen_ms": by_id[pid].end_ms,
                    })

            aliases = []
            for alias in extracted.get("aliases", []):
                pid = alias.get("revealed_passage_id", "")
                nid = alias.get("node_id", "").strip()
                form = alias.get("surface_form", "").strip()
                if nid in node_ids and pid in by_id and form:
                    aliases.append({
                        "node_id": nid,
                        "surface_form": form,
                        "revealed_at_ms": by_id[pid].end_ms,
                    })

            edges = []
            edge_ids = set()
            for edge in extracted.get("edges", []):
                eid = edge.get("edge_id", "").strip()
                from_id = edge.get("from_id", "").strip()
                to_id = edge.get("to_id", "").strip()
                pid = edge.get("passage_id", "").strip()
                verbatim = edge.get("verbatim", "")
                relation = edge.get("relation", "").strip()
                if (
                    eid and eid not in edge_ids
                    and from_id in node_ids and to_id in node_ids and from_id != to_id
                    and pid in by_id and verbatim.strip() and verbatim in by_id[pid].text
                    and 1 <= len(relation) <= 60
                ):
                    edge_ids.add(eid)
                    edges.append({
                        "edge_id": eid,
                        "from_id": from_id,
                        "to_id": to_id,
                        "relation": relation,
                        "passage_id": pid,
                        "verbatim": verbatim,
                    })

            out_path = graph_root / book_id / f"{version}.json"
            out_path.parent.mkdir(parents=True, exist_ok=True)
            out_path.write_text(
                json.dumps(
                    {
                        "manifest_fingerprint": loaded.package.manifest_fingerprint,
                        "nodes": nodes,
                        "aliases": aliases,
                        "edges": edges,
                    },
                    indent=2,
                    ensure_ascii=False,
                ) + "\n",
                encoding="utf-8",
            )
            print(f"Wrote {out_path}: {len(nodes)} nodes, {len(aliases)} aliases, {len(edges)} edges")

    loaded_graphs = load_character_graphs(graph_root, library)
    print(f"Validated {len(loaded_graphs)} character graphs.")


if __name__ == "__main__":
    asyncio.run(build_all())
