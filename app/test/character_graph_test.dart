import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loreflow/character_graph.dart';
import 'package:loreflow/help_client.dart';

void main() {
  const sampleGraph = CharacterGraph(
    nodes: [
      GraphNode(
        id: 'alice',
        canonicalName: 'Alice',
        kind: 'person',
        firstSeenMs: 1000,
      ),
      GraphNode(
        id: 'bob',
        canonicalName: 'Bob',
        kind: 'person',
        firstSeenMs: 1000,
      ),
      GraphNode(
        id: 'vance',
        canonicalName: 'House Vance',
        kind: 'house',
        firstSeenMs: 5000,
      ),
    ],
    aliases: [
      GraphAlias(
        nodeId: 'alice',
        surfaceForm: 'the courier',
        revealedAtMs: 1000,
      ),
      GraphAlias(
        nodeId: 'alice',
        surfaceForm: 'Lady Alice',
        revealedAtMs: 5000,
      ),
    ],
    edges: [
      GraphEdge(
        id: 'e1',
        fromId: 'alice',
        toId: 'bob',
        relation: 'friends',
        passageId: 'p1',
        verbatim: 'Alice met Bob at the harbour market.',
        chapterLabel: 'Chapter 1',
        endMs: 1500,
      ),
      GraphEdge(
        id: 'e2',
        fromId: 'bob',
        toId: 'vance',
        relation: 'clerk',
        passageId: 'p2',
        verbatim: 'Bob worked as a clerk for House Vance.',
        chapterLabel: 'Chapter 2',
        endMs: 5000,
      ),
    ],
  );

  test('snapshotAt hides future nodes, aliases, and edges', () {
    final early = sampleGraph.snapshotAt(2000);
    expect(early.nodes.map((n) => n.id), ['alice', 'bob']);
    expect(early.aliasesByNode['alice'], ['the courier']);
    expect(early.edges.map((e) => e.id), ['e1']);

    final late = sampleGraph.snapshotAt(5000);
    expect(late.nodes.map((n) => n.id), ['alice', 'bob', 'vance']);
    expect(late.aliasesByNode['alice'], ['the courier', 'Lady Alice']);
    expect(late.edges.map((e) => e.id), ['e1', 'e2']);
  });

  test('HelpInput includes graph_entities when provided', () {
    const identity = (
      requestId: 'r1',
      bookId: 'b1',
      packageVersion: 'v1',
      manifestFingerprint: 'fp1',
      cutoffMs: 1500,
    );
    final payload = const HelpInput(
      identity,
      HelpMode.question,
      question: 'Where did Alice and Bob meet?',
      graphEntities: ['Alice', 'Bob'],
    ).toJson();
    expect(payload['graph_entities'], ['Alice', 'Bob']);
  });

  testWidgets(
    'CharacterGraphView opens edge sheet and returns GraphAskRequest',
    (tester) async {
      GraphAskRequest? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await Navigator.of(context).push<GraphAskRequest>(
                      MaterialPageRoute(
                        builder: (_) => const CharacterGraphView(
                          bookTitle: 'Sample Book',
                          graph: sampleGraph,
                          positionMs: 2000,
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Bob'), findsOneWidget);
      expect(find.text('friends'), findsOneWidget);
      expect(find.text('House Vance'), findsNothing);

      await tester.tap(find.text('friends'));
      await tester.pumpAndSettle();
      expect(find.text('Where did they meet?'), findsOneWidget);

      await tester.tap(find.text('Where did they meet?'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.entities, ['Alice', 'Bob']);
      expect(result!.question, 'Where did Alice and Bob meet?');
      expect(result!.submitNow, isTrue);
    },
  );
}
