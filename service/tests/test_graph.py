import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

import httpx
import numpy as np

from service.api import HelpService, create_app
from service.graph import CharacterGraph, GraphAlias, GraphEdge, GraphNode, load_character_graphs
from service.help_contract import ContentPackage, Passage


def _sample_package():
    passages = (
        Passage("p1", "c1", 0, 1000, "Alice met Bob at the harbour market."),
        Passage("p2", "c1", 1000, 2000, "Bob worked as a clerk for House Vance."),
        Passage("p3", "c2", 2000, 3000, "House Vance owed a debt to the Magistrate."),
        Passage("p4", "c2", 3000, 4000, "The stranger was revealed to be Lord Vance."),
    )
    return ContentPackage("fp1", 4000, passages)


def _sample_graph():
    return CharacterGraph(
        manifest_fingerprint="fp1",
        nodes=(
            GraphNode("alice", "Alice", "person", 1000),
            GraphNode("bob", "Bob", "person", 1000),
            GraphNode("vance", "House Vance", "house", 2000),
            GraphNode("magistrate", "Magistrate", "role", 3000),
        ),
        aliases=(
            GraphAlias("vance", "the stranger", 2000),
            GraphAlias("vance", "Lord Vance", 4000),
        ),
        edges=(
            GraphEdge("e1", "alice", "bob", "friends", "p1", "c1", 1000, "Alice met Bob at the harbour market."),
            GraphEdge("e2", "bob", "vance", "clerk", "p2", "c1", 2000, "Bob worked as a clerk for House Vance."),
            GraphEdge("e3", "vance", "magistrate", "owes debt", "p3", "c2", 3000, "House Vance owed a debt to the Magistrate."),
        ),
    )


class CharacterGraphTest(unittest.IsolatedAsyncioTestCase):
    def test_cutoff_hides_future_nodes_aliases_and_edges(self):
        graph = _sample_graph()
        early = graph.snapshot_json(2000)
        self.assertEqual([n["node_id"] for n in early["nodes"]], ["alice", "bob", "vance"])
        self.assertEqual([e["edge_id"] for e in early["edges"]], ["e1", "e2"])
        vance_early = next(n for n in early["nodes"] if n["node_id"] == "vance")
        self.assertEqual(vance_early["aliases"], ["the stranger"])

        late = graph.snapshot_json(4000)
        self.assertEqual([n["node_id"] for n in late["nodes"]], ["alice", "bob", "vance", "magistrate"])
        self.assertEqual([e["edge_id"] for e in late["edges"]], ["e1", "e2", "e3"])
        vance_late = next(n for n in late["nodes"] if n["node_id"] == "vance")
        self.assertEqual(vance_late["aliases"], ["the stranger", "Lord Vance"])

    def test_lineage_bfs_and_pair_selection_respect_cutoff(self):
        package = _sample_package()
        graph = _sample_graph()

        # Before p3 (3000 ms), Alice and Magistrate are not yet connected.
        self.assertEqual(graph.shortest_path_edges("alice", "magistrate", 2000), ())
        # At 3000 ms, BFS finds Alice -> Bob -> House Vance -> Magistrate.
        path = graph.shortest_path_edges("alice", "magistrate", 3000)
        self.assertEqual([e.edge_id for e in path], ["e1", "e2", "e3"])

        selected = graph.select_passages(
            "Remind me how Alice is connected to the Magistrate right now?",
            3000,
            package,
        )
        self.assertEqual([p.passage_id for p in selected], ["p1", "p2", "p3"])

        # Pair query via explicit graph_entities (like tapping Alice---Bob in the UI).
        pair = graph.select_passages(
            "Where did Alice and Bob meet?",
            1000,
            package,
            graph_entities=("Alice", "Bob"),
        )
        self.assertEqual([p.passage_id for p in pair], ["p1"])

    def test_loader_validates_fingerprint_and_verbatim_quotes(self):
        package = _sample_package()
        library = {("sample", "v1"): SimpleNamespace(package=package)}
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "sample"
            target.mkdir(parents=True)
            doc = {
                "manifest_fingerprint": "fp1",
                "nodes": [
                    {"node_id": "alice", "canonical_name": "Alice", "kind": "person", "first_seen_ms": 1000},
                    {"node_id": "bob", "canonical_name": "Bob", "kind": "person", "first_seen_ms": 1000},
                ],
                "aliases": [],
                "edges": [
                    {
                        "edge_id": "e1",
                        "from_id": "alice",
                        "to_id": "bob",
                        "relation": "friends",
                        "passage_id": "p1",
                        "verbatim": "Alice met Bob",
                    }
                ],
            }
            (target / "v1.json").write_text(json.dumps(doc), encoding="utf-8")
            loaded = load_character_graphs(root, library)
            self.assertIn(("sample", "v1"), loaded)

            # Bad verbatim quote is rejected.
            doc["edges"][0]["verbatim"] = "invented quote"
            (target / "v1.json").write_text(json.dumps(doc), encoding="utf-8")
            with self.assertRaises(ValueError):
                load_character_graphs(root, library)

    async def test_graph_endpoint_returns_cutoff_scoped_snapshot(self):
        package = _sample_package()
        graph = _sample_graph()
        loaded = SimpleNamespace(
            package=package,
            index=SimpleNamespace(vectors=np.zeros((4, 2), dtype=np.float32)),
            title="Sample",
        )
        service = HelpService(
            {("sample", "v1"): loaded},
            lambda _: np.zeros(2, dtype=np.float32),
            object(),
            graphs={("sample", "v1"): graph},
        )
        app = create_app(service=service)
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test",
        ) as client:
            res = await client.get("/v1/graph/sample/v1", params={"cutoff_ms": 2000})
            self.assertEqual(res.status_code, 200)
            body = res.json()
            self.assertEqual([n["node_id"] for n in body["nodes"]], ["alice", "bob", "vance"])
            self.assertEqual([e["edge_id"] for e in body["edges"]], ["e1", "e2"])
            self.assertEqual((await client.get("/v1/graph/sample/v1", params={"cutoff_ms": 99999})).status_code, 422)
            self.assertEqual((await client.get("/v1/graph/missing/v1", params={"cutoff_ms": 0})).status_code, 409)

    def test_find_entities_matches_honorifics_without_periods(self):
        graph = CharacterGraph(
            manifest_fingerprint="fp1",
            nodes=(
                GraphNode("mrs_hudson", "Mrs. Hudson", "person", 1000),
                GraphNode("holmes", "Sherlock Holmes", "person", 1000),
            ),
            aliases=(),
            edges=(),
        )
        matched = graph.find_entities(
            "What was the relation between Mrs Hudson and Sherlock Holmes?",
            1000,
        )
        self.assertEqual(matched, ("mrs_hudson", "holmes"))
