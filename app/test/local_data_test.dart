import 'dart:io';

import 'package:loreflow/library.dart';
import 'package:loreflow/local_data.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const firstBook = (bookId: 'a', version: '2');
const secondBook = (bookId: 'b', version: '2');
const oldEdition = (bookId: 'a', version: '1');

ProgressSnapshot snapshot(int end, int revision) => ProgressSnapshot(
  positionMs: end,
  ranges: [(startMs: 0, endMs: end)],
  revision: revision,
);

NotebookEntry note(
  String id,
  int createdAt, {
  BookKey book = firstBook,
  int anchor = 10,
  int sourceEnd = 15,
  NoteKind kind = NoteKind.question,
}) => NotebookEntry(
  id: id,
  book: book,
  kind: kind,
  chapterLabel: 'Chapter 1',
  anchorMs: anchor,
  cutoffMs: 50,
  createdAt: createdAt,
  editedAt: createdAt,
  userText: 'User writing $id',
  answer: 'Original answer $id',
  sources: [
    (passageId: 'p1', chapterLabel: 'Chapter 2', startMs: 1, endMs: sourceEnd),
  ],
);

void main() {
  late Directory temporary;
  late Database database;
  late LocalData store;
  late String path;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('loreflow-test-');
    path = '${temporary.path}/local.sqlite';
    database = sqlite3.open(path);
    store = LocalData(database);
  });

  tearDown(() {
    store.close();
    temporary.deleteSync(recursive: true);
  });

  test('progress and ranges are atomic and newer revisions win', () {
    store.saveProgress(firstBook, snapshot(10, 1));
    database.execute('''
      CREATE TRIGGER reject_range BEFORE INSERT ON played_range
      WHEN NEW.end_ms = 20
      BEGIN SELECT RAISE(ABORT, 'test failure'); END
    ''');
    expect(
      () => store.saveProgress(firstBook, snapshot(20, 2)),
      throwsException,
    );
    final saved = store.loadProgress(firstBook)!;
    expect(saved.positionMs, 10);
    expect(saved.ranges, [(startMs: 0, endMs: 10)]);
    database.execute('DROP TRIGGER reject_range');
    store.saveProgress(firstBook, snapshot(30, 3));
    store.saveProgress(firstBook, snapshot(20, 2));
    expect(store.loadProgress(firstBook)!.positionMs, 30);
    expect(store.loadProgress(firstBook)!.ranges, [(startMs: 0, endMs: 30)]);
  });

  test('failed snapshot survives a book switch and never overwrites newer progress', () {
    final progress = ProgressRepository(store);
    expect(progress.save(firstBook, snapshot(10, 1)), isTrue);
    database.execute('''
      CREATE TRIGGER reject_progress BEFORE UPDATE ON progress
      WHEN NEW.book_id = 'a' AND NEW.version = '2'
      BEGIN SELECT RAISE(ABORT, 'test failure'); END
    ''');
    expect(progress.save(firstBook, snapshot(20, 2)), isFalse);
    expect(progress.retry(firstBook), isFalse);
    expect(progress.save(secondBook, snapshot(45, 1)), isTrue);
    expect(progress.read(firstBook)!.positionMs, 20);
    expect(progress.read(oldEdition), isNull);
    expect(progress.save(firstBook, snapshot(30, 3)), isFalse);
    expect(progress.save(firstBook, snapshot(25, 2)), isFalse);
    expect(progress.read(firstBook)!.positionMs, 30);
    database.execute('DROP TRIGGER reject_progress');
    progress.retryOtherBooks(secondBook);
    expect(progress.retry(firstBook), isTrue);
    expect(store.loadProgress(firstBook)!.positionMs, 30);
    expect(store.loadProgress(secondBook)!.positionMs, 45);
    expect(store.loadProgress(oldEdition), isNull);
  });

  test(
    'notes hide future text and timestamps until both boundaries are reached',
    () {
      final entries = [
        note('earlier', 1),
        note('newer', 2, anchor: 15),
        note('future-anchor', 3, anchor: 16),
        note('future-evidence', 4, sourceEnd: 17),
        note('previous', 5, book: oldEdition),
        note('different-book', 6, book: secondBook),
        note(
          'other-edition-different-book',
          7,
          book: (bookId: 'b', version: '1'),
        ),
      ];
      entries.forEach(store.saveNote);
      final page = store.notebook(firstBook, 15);
      expect(page.entries.map((entry) => entry.id), ['newer', 'earlier']);
      expect(page.hiddenCount, 2);
      expect(page.olderCount, 1);
      expect(store.notebook(firstBook, 14).entries, isEmpty);
      expect(store.notebook(firstBook, 17).hiddenCount, 0);
      expect(store.olderNotes(firstBook).map((entry) => entry.id), [
        'previous',
      ]);
    },
  );

  test(
    'note saves are atomic, originals survive edits and deletion cascades',
    () {
      final entry = note('saved', 1);
      database.execute('''
      CREATE TRIGGER reject_source BEFORE INSERT ON notebook_source
      BEGIN SELECT RAISE(ABORT, 'test failure'); END
    ''');
      expect(() => store.saveNote(entry), throwsException);
      expect(store.notebook(firstBook, 100).entries, isEmpty);
      database.execute('DROP TRIGGER reject_source');
      store.saveNote(entry);
      store.editNote(entry, 'Updated annotation', 2);
      final saved = store.notebook(firstBook, 100).entries.single;
      expect(saved.userText, entry.userText);
      expect(saved.answer, entry.answer);
      expect(saved.editedAt, 2);
      expect(saved.annotation, 'Updated annotation');
      expect(saved.sources, entry.sources);
      store.deleteNote(entry);
      expect(database.select('SELECT * FROM notebook_source'), isEmpty);
    },
  );

  test('Night mode persists both explicit choices across restarts', () {
    expect(store.nightMode, isNull);
    for (final value in [true, false]) {
      store.setNightMode(value);
      store.close();
      database = sqlite3.open(path);
      store = LocalData(database);
      expect(store.nightMode, value);
    }
  });

  test('version-one saved content survives update and restart', () {
    final previous = note('previous', 3, book: oldEdition);
    store.saveNote(previous);
    store.saveProgress(oldEdition, snapshot(15, 1));
    database.execute('''
      ALTER TABLE notebook DROP COLUMN annotation;
      DROP TABLE preference;
      PRAGMA user_version = 1;
    ''');
    store.close();
    database = sqlite3.open(path);
    store = LocalData(database);
    final migrated = store.olderNotes(firstBook).single;
    expect(migrated.answer, previous.answer);
    expect(migrated.sources, previous.sources);
    expect(store.loadProgress(oldEdition)!.positionMs, 15);
    expect(store.rewindEnabled, isFalse);
    store.setRewindEnabled(true);
    expect(store.rewindEnabled, isTrue);
  });
}
