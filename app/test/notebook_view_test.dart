import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loreflow/library.dart';
import 'package:loreflow/local_data.dart';
import 'package:loreflow/notebook_view.dart';
import 'package:loreflow/playback.dart';
import 'package:sqlite3/sqlite3.dart';

const book = Book(
  key: (bookId: 'a', version: 'v2'),
  fingerprint: 'x',
  title: 'Book A',
  author: 'Author A',
  narrator: 'Narrator A',
  durationMs: 120000,
  audioAsset: 'unneeded',
  chapters: [Chapter('c1', 'Chapter 1', 0)],
  passages: {},
);

class FakeNarration implements Narration {
  final _events = StreamController<PlaybackReport>.broadcast();
  int sequence = 0;

  @override
  Stream<PlaybackReport> get events => _events.stream;

  void move(int position, PlaybackCause cause) {
    _events.add(
      PlaybackReport(
        sessionId: 'qa',
        sequence: ++sequence,
        positionMs: position,
        playing: cause == PlaybackCause.tick,
        cause: cause,
        ranges: const [(startMs: 0, endMs: 1000)],
      ),
    );
  }

  @override
  Future<PlaybackReport> open(Book book, String sessionId, int positionMs) =>
      throw UnimplementedError();

  @override
  Future<PlaybackReport> play(String sessionId, {bool automatic = false}) =>
      throw UnimplementedError();

  @override
  Future<PlaybackReport> pause(String sessionId, {bool forHelp = false}) =>
      throw UnimplementedError();

  @override
  Future<PlaybackReport> seek(
    String sessionId,
    int positionMs, {
    bool automatic = false,
  }) => throw UnimplementedError();

  @override
  Future<PlaybackReport> close(String sessionId) => throw UnimplementedError();
}

NotebookEntry buildNote(
  String id,
  BookKey key,
  int position, {
  int? sourceEnd,
  NoteKind kind = NoteKind.theory,
}) => NotebookEntry(
  id: id,
  book: key,
  kind: kind,
  chapterLabel: 'Saved label',
  anchorMs: position,
  cutoffMs: position,
  createdAt: position,
  editedAt: position,
  userText: id,
  answer: kind == NoteKind.question ? 'Saved answer text' : null,
  sources: [
    if (sourceEnd != null)
      (
        passageId: 'p',
        chapterLabel: 'Source label',
        startMs: position,
        endMs: sourceEnd,
      ),
  ],
);

void main() {
  late LocalData storage;
  late FakeNarration narration;
  late PlaybackSession session;

  setUp(() {
    storage = LocalData(sqlite3.openInMemory());
    narration = FakeNarration();
    session = PlaybackSession(
      book: book,
      id: 'qa',
      narration: narration,
      progress: ProgressRepository(storage),
    );
    storage.saveNote(buildNote('Same-second secret', book.key, 10500));
    storage.saveNote(
      buildNote('Future evidence', book.key, 9900, sourceEnd: 10500),
    );
    storage.saveNote(
      buildNote(
        'Same book old edition',
        (bookId: 'a', version: 'v1'),
        100,
        sourceEnd: 200,
        kind: NoteKind.question,
      ),
    );
    storage.saveNote(
      buildNote('Other book old edition', (bookId: 'b', version: 'v1'), 100),
    );
  });

  tearDown(() => storage.close());

  testWidgets(
    'seeking to the exact anchor and evidence boundary reveals notes',
    (tester) async {
      narration.move(10100, PlaybackCause.seek);
      await tester.pumpWidget(
        MaterialApp(
          home: NotebookView(data: storage, playback: session),
        ),
      );
      expect(find.textContaining('2 hidden'), findsOneWidget);
      expect(find.text('Same-second secret'), findsNothing);
      expect(find.text('Future evidence'), findsNothing);
      narration.move(10500, PlaybackCause.seek);
      await tester.pumpAndSettle();
      expect(find.text('Same-second secret'), findsOneWidget);
      expect(find.text('Future evidence'), findsOneWidget);
    },
  );

  testWidgets('edition gate only yields notes from the same book', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: NotebookView(data: storage, playback: session),
      ),
    );
    await tester.tap(find.text('Notes from a different edition'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('timestamps refer to an earlier recording'),
      findsOneWidget,
    );
    expect(find.text('Same book old edition'), findsNothing);
    await tester.tap(find.text('View notes'));
    await tester.pumpAndSettle();
    expect(find.text('Same book old edition'), findsOneWidget);
    expect(find.text('Other book old edition'), findsNothing);
    expect(find.text('Future evidence'), findsNothing);
    await tester.tap(find.text('Same book old edition'));
    await tester.pumpAndSettle();
    expect(find.text('Source label · 0:00'), findsOneWidget);
    expect(find.text('Jump'), findsNothing);
  });

  testWidgets('rewinding hides a now-future note being edited', (tester) async {
    narration.move(10700, PlaybackCause.seek);
    await tester.pumpWidget(
      MaterialApp(
        home: NotebookView(data: storage, playback: session),
      ),
    );
    await tester.tap(find.text('Same-second secret'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit writing'));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(TextField, 'Same-second secret'),
      findsOneWidget,
    );
    narration.move(5000, PlaybackCause.autoSeek);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Same-second secret'), findsNothing);
  });
}
