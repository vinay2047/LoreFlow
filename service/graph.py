"""Temporal, spoiler-gated character relationship graph for story help."""

import re
from collections import defaultdict, deque
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

from service.content import read_json, require
from service.help_contract import ContentPackage, Passage

GRAPH_ENTITY_LIMIT = 2


@dataclass(frozen=True)
class GraphNode:
    node_id: str
    canonical_name: str
    kind: str
    first_seen_ms: int


@dataclass(frozen=True)
class GraphAlias:
    node_id: str
    surface_form: str
    revealed_at_ms: int


@dataclass(frozen=True)
class GraphEdge:
    edge_id: str
    from_id: str
    to_id: str
    relation: str
    passage_id: str
    chapter_id: str
    end_ms: int
    verbatim: str


class CharacterGraph:
    """In-memory character graph supporting cutoff-scoped filtering and BFS lineage."""

    def __init__(
        self,
        manifest_fingerprint: str,
        nodes: Sequence[GraphNode],
        aliases: Sequence[GraphAlias],
        edges: Sequence[GraphEdge],
    ):
        self.manifest_fingerprint = manifest_fingerprint
        self.nodes = tuple(sorted(nodes, key=lambda n: (n.first_seen_ms, n.node_id)))
        self.nodes_by_id = {n.node_id: n for n in self.nodes}
        self.aliases = tuple(sorted(aliases, key=lambda a: (a.revealed_at_ms, a.surface_form)))
        self.edges = tuple(sorted(edges, key=lambda e: (e.end_ms, e.edge_id)))

    def visible_nodes(self, cutoff_ms: int) -> tuple[GraphNode, ...]:
        return tuple(node for node in self.nodes if node.first_seen_ms <= cutoff_ms)

    def visible_aliases(self, cutoff_ms: int) -> tuple[GraphAlias, ...]:
        return tuple(
            alias
            for alias in self.aliases
            if alias.revealed_at_ms <= cutoff_ms
            and self.nodes_by_id[alias.node_id].first_seen_ms <= cutoff_ms
        )

    def visible_edges(self, cutoff_ms: int) -> tuple[GraphEdge, ...]:
        return tuple(
            edge
            for edge in self.edges
            if edge.end_ms <= cutoff_ms
            and self.nodes_by_id[edge.from_id].first_seen_ms <= cutoff_ms
            and self.nodes_by_id[edge.to_id].first_seen_ms <= cutoff_ms
        )

    def snapshot_json(self, cutoff_ms: int) -> dict:
        aliases_by_node: dict[str, list[str]] = defaultdict(list)
        for alias in self.visible_aliases(cutoff_ms):
            if alias.surface_form not in aliases_by_node[alias.node_id]:
                aliases_by_node[alias.node_id].append(alias.surface_form)
        return {
            "nodes": [
                {
                    "node_id": node.node_id,
                    "canonical_name": node.canonical_name,
                    "kind": node.kind,
                    "first_seen_ms": node.first_seen_ms,
                    "aliases": aliases_by_node.get(node.node_id, []),
                }
                for node in self.visible_nodes(cutoff_ms)
            ],
            "edges": [
                {
                    "edge_id": edge.edge_id,
                    "from_id": edge.from_id,
                    "to_id": edge.to_id,
                    "relation": edge.relation,
                    "passage_id": edge.passage_id,
                    "chapter_id": edge.chapter_id,
                    "end_ms": edge.end_ms,
                    "verbatim": edge.verbatim,
                }
                for edge in self.visible_edges(cutoff_ms)
            ],
        }

    def surface_forms(self, node_id: str, cutoff_ms: int) -> tuple[str, ...]:
        node = self.nodes_by_id.get(node_id)
        if node is None or node.first_seen_ms > cutoff_ms:
            return ()
        forms = [node.canonical_name]
        for alias in self.visible_aliases(cutoff_ms):
            if alias.node_id == node_id and alias.surface_form not in forms:
                forms.append(alias.surface_form)
        return tuple(forms)

    @staticmethod
    def _entity_pattern(form: str) -> re.Pattern[str]:
        parts = [re.escape(part) for part in re.sub(r"\.\s+", ". ", form.strip()).split()]
        body = r"\s+".join(part[:-2] + r"\.?" if part.endswith(r"\.") else part for part in parts)
        return re.compile(rf"(?<!\w){body}(?!\w)", re.IGNORECASE)

    def find_entities(self, text: str | None, cutoff_ms: int) -> tuple[str, ...]:
        """Return distinct reached node_ids mentioned in text, ordered by first appearance."""
        if not text:
            return ()
        candidates: list[tuple[str, str]] = []
        for node in self.visible_nodes(cutoff_ms):
            candidates.append((node.canonical_name, node.node_id))
        for alias in self.visible_aliases(cutoff_ms):
            candidates.append((alias.surface_form, alias.node_id))
        # Match longer surface forms first so full names take precedence over short surnames.
        candidates.sort(key=lambda item: (-len(item[0]), item[1]))
        hits: list[tuple[int, str]] = []
        seen_nodes: set[str] = set()
        for form, node_id in candidates:
            if node_id in seen_nodes:
                continue
            pattern = self._entity_pattern(form)
            if match := pattern.search(text):
                seen_nodes.add(node_id)
                hits.append((match.start(), node_id))
        hits.sort(key=lambda item: item[0])
        return tuple(node_id for _, node_id in hits)

    def shortest_path_edges(
        self, source_id: str, target_id: str, cutoff_ms: int,
    ) -> tuple[GraphEdge, ...]:
        """Find the shortest undirected path between two reached nodes at cutoff_ms."""
        if source_id == target_id:
            return ()
        edges = self.visible_edges(cutoff_ms)
        adjacency: dict[str, list[tuple[str, GraphEdge]]] = defaultdict(list)
        for edge in edges:
            adjacency[edge.from_id].append((edge.to_id, edge))
            adjacency[edge.to_id].append((edge.from_id, edge))
        if source_id not in adjacency or target_id not in adjacency:
            return ()

        queue = deque([source_id])
        parent: dict[str, tuple[str, GraphEdge] | None] = {source_id: None}
        while queue:
            current = queue.popleft()
            if current == target_id:
                path: list[GraphEdge] = []
                cursor = target_id
                while (step := parent[cursor]) is not None:
                    prev_node, edge = step
                    path.append(edge)
                    cursor = prev_node
                path.reverse()
                return tuple(path)
            for neighbor, edge in adjacency[current]:
                if neighbor not in parent:
                    parent[neighbor] = (current, edge)
                    queue.append(neighbor)
        return ()

    def select_passages(
        self,
        question: str | None,
        cutoff_ms: int,
        package: ContentPackage,
        *,
        graph_entities: Sequence[str] = (),
    ) -> tuple[Passage, ...]:
        """Collect eligible passages supporting lineage paths and entity-pair interactions."""
        resolved: list[str] = []
        for label in graph_entities:
            for node_id in self.find_entities(label, cutoff_ms):
                if node_id not in resolved:
                    resolved.append(node_id)
        if len(resolved) < GRAPH_ENTITY_LIMIT:
            for node_id in self.find_entities(question, cutoff_ms):
                if node_id not in resolved:
                    resolved.append(node_id)
        if not resolved:
            return ()

        passages_by_id = {p.passage_id: p for p in package.passages if p.end_ms <= cutoff_ms}
        selected: dict[str, Passage] = {}
        edges = self.visible_edges(cutoff_ms)

        if len(resolved) >= 2:
            source_id, target_id = resolved[0], resolved[1]
            # 1. Shortest lineage path edges between the two entities.
            for edge in self.shortest_path_edges(source_id, target_id, cutoff_ms):
                if passage := passages_by_id.get(edge.passage_id):
                    selected[passage.passage_id] = passage
            # 2. Direct edges between the pair (may be multiple across time).
            pair = {source_id, target_id}
            for edge in edges:
                if {edge.from_id, edge.to_id} == pair:
                    if passage := passages_by_id.get(edge.passage_id):
                        selected[passage.passage_id] = passage
            # 3. Eligible passages where both entities (or reached aliases) co-occur.
            forms_a = tuple(
                self._entity_pattern(f)
                for f in self.surface_forms(source_id, cutoff_ms)
            )
            forms_b = tuple(
                self._entity_pattern(f)
                for f in self.surface_forms(target_id, cutoff_ms)
            )
            for passage in passages_by_id.values():
                if (any(p.search(passage.text) for p in forms_a)
                        and any(p.search(passage.text) for p in forms_b)):
                    selected[passage.passage_id] = passage
        else:
            focus_id = resolved[0]
            for edge in edges:
                if edge.from_id == focus_id or edge.to_id == focus_id:
                    if passage := passages_by_id.get(edge.passage_id):
                        selected[passage.passage_id] = passage

        return tuple(sorted(selected.values(), key=lambda p: (p.start_ms, p.passage_id)))


def load_character_graphs(root: Path, library: Mapping[tuple[str, str], object]) -> dict[tuple[str, str], CharacterGraph]:
    """Load and validate manifest-matched character graphs for the loaded library."""
    graphs: dict[tuple[str, str], CharacterGraph] = {}
    if not root.is_dir():
        return graphs
    for identity, loaded in library.items():
        book, version = identity
        path = root / book / f"{version}.json"
        if not path.is_file():
            continue
        document = read_json(path)
        require(
            isinstance(document, dict)
            and set(document) == {"manifest_fingerprint", "nodes", "aliases", "edges"}
            and isinstance(document["manifest_fingerprint"], str)
            and isinstance(document["nodes"], list)
            and isinstance(document["aliases"], list)
            and isinstance(document["edges"], list),
            f"Invalid character graph document in {path}",
        )
        package = loaded.package
        if document["manifest_fingerprint"] != package.manifest_fingerprint:
            continue

        passages = {p.passage_id: p for p in package.passages}
        nodes: list[GraphNode] = []
        node_ids: set[str] = set()
        for raw in document["nodes"]:
            require(
                isinstance(raw, dict)
                and set(raw) == {"node_id", "canonical_name", "kind", "first_seen_ms"}
                and isinstance(raw["node_id"], str) and raw["node_id"].strip()
                and isinstance(raw["canonical_name"], str) and raw["canonical_name"].strip()
                and raw["kind"] in ("person", "house", "role", "place")
                and type(raw["first_seen_ms"]) is int
                and 0 <= raw["first_seen_ms"] <= package.duration_ms,
                f"Invalid graph node in {path}",
            )
            require(raw["node_id"] not in node_ids, f"Duplicate graph node_id in {path}")
            node_ids.add(raw["node_id"])
            nodes.append(GraphNode(
                node_id=raw["node_id"],
                canonical_name=raw["canonical_name"].strip(),
                kind=raw["kind"],
                first_seen_ms=raw["first_seen_ms"],
            ))

        aliases: list[GraphAlias] = []
        for raw in document["aliases"]:
            require(
                isinstance(raw, dict)
                and set(raw) == {"node_id", "surface_form", "revealed_at_ms"}
                and isinstance(raw["node_id"], str) and raw["node_id"] in node_ids
                and isinstance(raw["surface_form"], str) and raw["surface_form"].strip()
                and type(raw["revealed_at_ms"]) is int
                and 0 <= raw["revealed_at_ms"] <= package.duration_ms,
                f"Invalid graph alias in {path}",
            )
            aliases.append(GraphAlias(
                node_id=raw["node_id"],
                surface_form=raw["surface_form"].strip(),
                revealed_at_ms=raw["revealed_at_ms"],
            ))

        edges: list[GraphEdge] = []
        edge_ids: set[str] = set()
        for raw in document["edges"]:
            require(
                isinstance(raw, dict)
                and set(raw) == {"edge_id", "from_id", "to_id", "relation", "passage_id", "verbatim"}
                and isinstance(raw["edge_id"], str) and raw["edge_id"].strip()
                and raw["edge_id"] not in edge_ids
                and isinstance(raw["from_id"], str) and raw["from_id"] in node_ids
                and isinstance(raw["to_id"], str) and raw["to_id"] in node_ids
                and raw["from_id"] != raw["to_id"]
                and isinstance(raw["relation"], str) and 1 <= len(raw["relation"].strip()) <= 60
                and isinstance(raw["passage_id"], str) and raw["passage_id"] in passages
                and isinstance(raw["verbatim"], str) and raw["verbatim"].strip(),
                f"Invalid graph edge in {path}",
            )
            passage = passages[raw["passage_id"]]
            require(raw["verbatim"] in passage.text, f"Graph edge verbatim quote missing from passage in {path}")
            edge_ids.add(raw["edge_id"])
            edges.append(GraphEdge(
                edge_id=raw["edge_id"],
                from_id=raw["from_id"],
                to_id=raw["to_id"],
                relation=raw["relation"].strip(),
                passage_id=passage.passage_id,
                chapter_id=passage.chapter_id,
                end_ms=passage.end_ms,
                verbatim=raw["verbatim"],
            ))

        graphs[identity] = CharacterGraph(
            manifest_fingerprint=package.manifest_fingerprint,
            nodes=nodes,
            aliases=aliases,
            edges=edges,
        )
    return graphs
