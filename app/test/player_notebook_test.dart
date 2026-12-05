import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loreflow/help_client.dart';
import 'package:loreflow/help_session.dart';
import 'package:loreflow/library.dart';
import 'package:loreflow/local_data.dart';
import 'package:loreflow/main.dart';
import 'package:loreflow/playback.dart';
import 'package:sqlite3/sqlite3.dart';

const book = Book(
  key: (bookId: 'a', version: 'v2'),
  fingerprint: 'sample-hash',
  title: 'Mystery audiobook',
  author: 'Author A',
  narrator: 'Narrator A',
  durationMs: 120000,
  audioAsset: 'unneeded',
  chapters: [Chapter('c1', 'Saved chapter', 0)],
  passages: {
    'p1': (id: 'p1', chapterId: 'c1', startMs: 9900, endMs: 10000),
    'p2': (id: 'p2', chapterId: 'c1', startMs: 12400, endMs: 14000),
  },
);

class Player implements Narration {
  @override
  Stream<PlaybackReport> get events => const Stream.empty();
  int sequence = 0;
  int position = 15000;
  int? openedAt;
  int playCount = 0;

  PlaybackReport _report(String sessionId, PlaybackCause cause) =>
      PlaybackReport(
        sessionId: sessionId,
        sequence: ++sequence,
        positionMs: position,
        playing: false,
        cause: cause,
        ranges: const [(startMs: 0, endMs: 15000)],
      );

  @override
  Future<PlaybackReport> open(
    Book book,
    String sessionId,
    int positionMs,
  ) async {
    openedAt = positionMs;
    return _report(sessionId, PlaybackCause.opened);
  }

  @override
  Future<PlaybackReport> play(
    String sessionId, {
    bool automatic = false,
  }) async {
    playCount++;
    return _report(sessionId, PlaybackCause.started);
  }

  @override
  Future<PlaybackReport> pause(
    String sessionId, {
    bool forHelp = false,
  }) async => _report(sessionId, PlaybackCause.paused);
  @override
  Future<PlaybackReport> seek(
    String sessionId,
    int positionMs, {
    bool automatic = false,
  }) async {
    position = positionMs;
    return _report(
      sessionId,
      automatic ? PlaybackCause.autoSeek : PlaybackCause.seek,
    );
  }

  @override
  Future<PlaybackReport> close(String sessionId) async =>
      _report(sessionId, PlaybackCause.closed);
}

class WakePlayer extends Player implements WakePhrase {
  var wakePermissionRequests = 0;
  final wakeConfigures = <({bool enabled, bool visible})>[];

  @override
  Future<void> requestWakePermission() async {
    wakePermissionRequests++;
  }

  @override
  Stream<WakeEvent> get wakeEvents => const Stream.empty();

  @override
  Future<void> configureWake(
    String sessionId, {
    required bool enabled,
    required bool visible,
  }) async {
    wakeConfigures.add((enabled: enabled, visible: visible));
  }

  @override
  Future<PlaybackReport?> pauseForWake(String sessionId, int run) async => null;
}

class Speech implements PhoneSpeech {
  String? transcript;
  final spoken = <String>[];

  @override
  Future<String?> capture(
    String playerSession, {
    required void Function() onReady,
  }) async => transcript;
  @override
  Future<void> stopCapture() async {}
  @override
  Future<void> cancel({bool keepFocus = false}) async {}
  @override
  Future<bool> speak(
    String playerSession,
    String utteranceId,
    String text, {
    String language = 'en',
  }) async {
    spoken.add(text);
    return false;
  }
}

class Transport implements HelpTransport {
  Transport({this.twoSources = false});

  final bool twoSources;

  @override
  HelpCall submit(HelpInput input) {
    final save =
        input.voice && input.question == 'What does covert mean and save it';
    final question = save ? 'What does covert mean?' : input.question;
    final text = switch ((input.mode, question)) {
      (HelpMode.question, 'What does covert mean?') =>
        'Hidden from public view.',
      (HelpMode.question, _) => null,
      _ => 'The map was hidden.',
    };
    return (
      result: Future.value({
        ...input.toJson(),
        if (input.voice) 'resolved_mode': 'question',
        if (save) ...{'question': question, 'save_to_notebook': true},
        'outcome': text == null ? 'insufficient_evidence' : 'answer',
        'text': text ?? 'No evidence',
        'sources': [
          if (text != null)
            {
              'passage_id': 'p1',
              'chapter_id': 'c1',
              'start_ms': 9900,
              'end_ms': 10000,
            },
          if (text != null && twoSources)
            {
              'passage_id': 'p2',
              'chapter_id': 'c1',
              'start_ms': 12400,
              'end_ms': 14000,
            },
        ],
      }),
      cancel: () {},
    );
  }
}

Future<void> tapText(WidgetTester tester, String text) =>
    tapWidget(tester, find.text(text));

Future<void> tapWidget(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 5 && find.byType(SnackBar).evaluate().isNotEmpty; i++) {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Resume opens the saved position and starts playback', (
    tester,
  ) async {
    final store = LocalData(sqlite3.openInMemory());
    addTearDown(store.close);
    final progress = ProgressRepository(store);
    progress.save(
      book.key,
      ProgressSnapshot(positionMs: 15000, ranges: const [], revision: 1),
    );
    final player = Player();
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryView(
          books: const [book],
          data: store,
          progress: progress,
          narration: player,
          speech: Speech(),
          transport: Transport(),
        ),
      ),
    );

    expect(find.text('0:15 of 2:00'), findsOneWidget);
    await tapText(tester, 'Resume');

    expect(player.openedAt, 15000);
    expect(player.playCount, 1);
  });

  testWidgets('Active Listening is a library setting', (tester) async {
    final store = LocalData(sqlite3.openInMemory());
    addTearDown(store.close);
    final player = WakePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryView(
          books: const [book],
          data: store,
          progress: ProgressRepository(store),
          narration: player,
          speech: Speech(),
          transport: Transport(),
        ),
      ),
    );

    expect(find.text('Active Listening'), findsNothing);
    await tapWidget(tester, find.byTooltip('Listening settings'));
    expect(find.text('Active Listening'), findsOneWidget);
    expect(find.text('Say “Hey Jarvis” during narration.'), findsOneWidget);

    await tapWidget(tester, find.text('Active Listening'));
    expect(store.wakeEnabled, isTrue);
    expect(player.wakePermissionRequests, 1);
    expect(player.wakeConfigures, isEmpty);

    await tapWidget(tester, find.text('Active Listening'));
    expect(store.wakeEnabled, isFalse);
    expect(player.wakePermissionRequests, 1);
  });

  testWidgets('Player shows Active Listening status without a toggle', (
    tester,
  ) async {
    final store = LocalData(sqlite3.openInMemory());
    addTearDown(store.close);
    store.setWakeEnabled(true);
    final player = WakePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryView(
          books: const [book],
          data: store,
          progress: ProgressRepository(store),
          narration: player,
          speech: Speech(),
          transport: Transport(),
        ),
      ),
    );

    await tapWidget(
      tester,
      find.descendant(
        of: find.byType(InkWell),
        matching: find.text(book.title),
      ),
    );

    expect(find.text('Active listening on'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(player.wakeConfigures, isNotEmpty);
    expect(player.wakeConfigures.last, (enabled: true, visible: true));
    expect(player.wakePermissionRequests, 0);
  });

  testWidgets(
    'saving help after a seek shows it in Notebook at that position',
    (tester) async {
      final store = LocalData(sqlite3.openInMemory());
      addTearDown(store.close);
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryView(
            books: const [book],
            data: store,
            progress: ProgressRepository(store),
            narration: Player(),
            speech: Speech(),
            transport: Transport(),
          ),
        ),
      );
      await tapWidget(
        tester,
        find.descendant(
          of: find.byType(InkWell),
          matching: find.text(book.title),
        ),
      );
      tester.widget<Slider>(find.byType(Slider)).onChangeEnd!(24000);
      await tester.pumpAndSettle();
      await tapText(tester, 'Recap');
      await tapText(tester, 'Story so far');
      await tapText(tester, 'Save');
      await tapText(tester, 'Notebook');
      expect(find.text('Story so far · 0:24'), findsOneWidget);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back 10 seconds'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Notebook');
      expect(find.text('Story so far · 0:24'), findsNothing);
      expect(find.textContaining('1 hidden'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'voice saves a checked answer and each citation jumps to its audio position',
    (tester) async {
      const question = 'What does covert mean?';
      final store = LocalData(sqlite3.openInMemory());
      addTearDown(store.close);
      final player = Player();
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryView(
            books: const [book],
            data: store,
            progress: ProgressRepository(store),
            narration: player,
            speech: Speech()..transcript = 'What does covert mean and save it',
            transport: Transport(twoSources: true),
          ),
        ),
      );
      await tapWidget(
        tester,
        find.descendant(
          of: find.byType(InkWell),
          matching: find.text(book.title),
        ),
      );
      await tapText(tester, 'Ask');
      expect(find.text('Saved chapter · 0:09'), findsOneWidget);
      expect(find.text('Saved chapter · 0:12'), findsOneWidget);
      expect(find.text('Jump'), findsNothing);
      expect(find.text('Saved'), findsOneWidget);
      final note = store.notebook(book.key, 15000).entries.single;
      expect(note.userText, question);
      expect(note.answer, 'Hidden from public view.');

      for (final (index, position) in [9900, 12400].indexed) {
        await tapText(tester, 'Notebook');
        await tapText(tester, question);
        expect(find.text('Jump'), findsNWidgets(2));
        await tapWidget(tester, find.text('Jump').at(index));
        expect(find.byTooltip('Back to library'), findsOneWidget);
        expect(player.position, position);
        expect(player.playCount, 0);

        tester.widget<Slider>(find.byType(Slider)).onChangeEnd!(15000);
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'D-11 and D-12 save and restore all entry kinds, recover from a failed insert',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('reader-notebook-');
      final path = '${temp.path}/data.sqlite';
      final database = sqlite3.open(path);
      final store = LocalData(database);
      final speech = Speech();
      final progress = ProgressRepository(store);
      progress.save(
        book.key,
        ProgressSnapshot(
          positionMs: 15000,
          ranges: const [(startMs: 0, endMs: 15000)],
          revision: 1,
        ),
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryView(
            books: const [book],
            data: store,
            progress: progress,
            narration: Player(),
            speech: speech,
            transport: Transport(),
          ),
        ),
      );
      await tapWidget(
        tester,
        find.descendant(
          of: find.byType(InkWell),
          matching: find.text(book.title),
        ),
      );

      speech.transcript = 'What does covert mean?';
      await tapText(tester, 'Ask');
      expect(find.text('Hidden from public view.'), findsOneWidget);
      database.execute("""
      CREATE TRIGGER reject_source BEFORE INSERT ON notebook_source
      BEGIN SELECT RAISE(ABORT, 'test failure'); END
    """);
      await tapText(tester, 'Save');
      expect(store.notebook(book.key, 15000).entries, isEmpty);
      expect(find.text('Hidden from public view.'), findsOneWidget);
      expect(
        find.text('The item could not be saved. Try again.'),
        findsOneWidget,
      );
      database.execute('DROP TRIGGER reject_source');
      await tester.pumpAndSettle(const Duration(seconds: 5));
      await tapText(tester, 'Save');
      expect(
        store.notebook(book.key, 15000).entries.single.answer,
        'Hidden from public view.',
      );

      await tapText(tester, 'Recap');
      await tapText(tester, 'Last minute');
      expect(find.text('The map was hidden.'), findsOneWidget);
      expect(find.text('Last minute · through 0:15'), findsOneWidget);
      await tapText(tester, 'Save');

      await tester.pumpAndSettle(const Duration(seconds: 5));
      speech.transcript = null;
      await tapText(tester, 'Ask');
      await tester.enterText(find.byType(TextField), 'Who was there?');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(
        find.text("I couldn't find an answer in the story so far."),
        findsOneWidget,
      );
      await tapText(tester, 'Save');

      await tapText(tester, 'Notebook');
      await tester.tap(find.byTooltip('New note'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'I wonder whether the map was fake.',
      );
      await tapText(tester, 'Mark as Theory');
      await tapText(tester, 'Save');
      expect(find.text('I wonder whether the map was fake.'), findsOneWidget);
      await tapText(tester, 'I wonder whether the map was fake.');
      await tapText(tester, 'Edit writing');
      await tester.enterText(find.byType(TextField), 'The map might be fake.');
      await tapText(tester, 'Save');
      expect(find.text('The map might be fake.'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Who was there?');
      await tapText(tester, 'Delete');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Delete'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Who was there?'), findsNothing);
      final saved = store.notebook(book.key, 15000).entries;
      expect(saved.map((entry) => entry.kind), [
        NoteKind.theory,
        NoteKind.recapRecent,
        NoteKind.question,
      ]);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      store.close();
      final reopened = LocalData(sqlite3.open(path));
      addTearDown(reopened.close);
      expect(
        reopened
            .notebook(book.key, 15000)
            .entries
            .map((entry) => entry.userText),
        ['The map might be fake.', null, 'What does covert mean?'],
      );
      expect(
        reopened
            .notebook(book.key, 15000)
            .entries
            .last
            .sources
            .single
            .chapterLabel,
        'Saved chapter',
      );
      expect(reopened.notebook(book.key, 14999).hiddenCount, 3);
    },
  );
}
