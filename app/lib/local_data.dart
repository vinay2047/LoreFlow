import 'package:sqlite3/sqlite3.dart';

import 'library.dart';
import 'played_history.dart';

final class ProgressSnapshot {
  ProgressSnapshot({
    required this.positionMs,
    required Iterable<PlayedRange> ranges,
    required this.revision,
    this.updatedAt,
  }) : ranges = List.unmodifiable(ranges);

  final int positionMs;
  final List<PlayedRange> ranges;
  final int revision;
  final int? updatedAt;
}

enum NoteKind { question, recapRecent, recapStory, personal, theory }

typedef NoteSource = ({
  String passageId,
  String chapterLabel,
  int startMs,
  int endMs,
});

final class NotebookEntry {
  const NotebookEntry({
    required this.id,
    required this.book,
    required this.kind,
    required this.chapterLabel,
    required this.anchorMs,
    required this.cutoffMs,
    required this.createdAt,
    required this.editedAt,
    this.userText,
    this.answer,
    this.annotation,
    this.sources = const [],
  });

  final String id;
  final BookKey book;
  final NoteKind kind;
  final String chapterLabel;
  final int anchorMs;
  final int cutoffMs;
  final int createdAt;
  final int editedAt;
  final String? userText;
  final String? answer;
  final String? annotation;
  final List<NoteSource> sources;
}

typedef NotebookPage = ({
  List<NotebookEntry> entries,
  int hiddenCount,
  int olderCount,
});

abstract interface class ProgressStorage {
  ProgressSnapshot? loadProgress(BookKey book);

  void saveProgress(BookKey book, ProgressSnapshot snapshot);
}

final class ProgressRepository {
  ProgressRepository(this.storage);

  final ProgressStorage storage;
  final _pending = <BookKey, ProgressSnapshot>{};

  ProgressSnapshot? read(BookKey book) =>
      _pending[book] ?? storage.loadProgress(book);

  bool save(BookKey book, ProgressSnapshot snapshot) {
    final previous = _pending[book];
    if (previous == null || previous.revision < snapshot.revision) {
      _pending[book] = snapshot;
    }
    return retry(book);
  }

  bool retry(BookKey book) {
    final snapshot = _pending[book];
    if (snapshot == null) return true;
    try {
      storage.saveProgress(book, snapshot);
      _pending.remove(book);
      return true;
    } on Exception {
      return false;
    }
  }

  void retryOtherBooks(BookKey activeBook) {
    for (final book in _pending.keys.toList()) {
      if (book != activeBook) retry(book);
    }
  }
}

final class LocalData implements ProgressStorage {
  LocalData(Database db) : _db = db {
    _db.execute('PRAGMA foreign_keys = ON');
    _db.execute('PRAGMA busy_timeout = 250');
    _migrate();
  }

  final Database _db;

  void close() => _db.close();

  T _transaction<T>(T Function() operation) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = operation();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _migrate() {
    const latest = 3;
    final version = _db.select('PRAGMA user_version').single.values.single;
    if (version is! int || version > latest) {
      throw StateError('This database belongs to a newer version of LoreFlow');
    }
    if (version == latest) return;
    _transaction(() {
      if (version == 0) {
        _db.execute('''
          CREATE TABLE progress (
            book_id TEXT NOT NULL, version TEXT NOT NULL, position_ms INTEGER NOT NULL,
            revision INTEGER NOT NULL, updated_at INTEGER NOT NULL,
            PRIMARY KEY (book_id, version)
          );
          CREATE TABLE played_range (
            book_id TEXT NOT NULL, version TEXT NOT NULL, start_ms INTEGER NOT NULL,
            end_ms INTEGER NOT NULL, PRIMARY KEY (book_id, version, start_ms),
            FOREIGN KEY (book_id, version) REFERENCES progress ON DELETE CASCADE
          );
          CREATE TABLE notebook (
            id TEXT PRIMARY KEY NOT NULL, book_id TEXT NOT NULL, version TEXT NOT NULL,
            kind TEXT NOT NULL, user_text TEXT, answer TEXT, chapter_label TEXT NOT NULL,
            anchor_ms INTEGER NOT NULL, cutoff_ms INTEGER NOT NULL,
            created_at INTEGER NOT NULL, edited_at INTEGER NOT NULL
          );
          CREATE INDEX notebook_by_book ON notebook(book_id, version, created_at DESC);
          CREATE TABLE notebook_source (
            entry_id TEXT NOT NULL REFERENCES notebook ON DELETE CASCADE,
            passage_id TEXT NOT NULL, chapter_label TEXT NOT NULL,
            start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
            PRIMARY KEY (entry_id, passage_id)
          );
        ''');
      }
      if (version < 2) {
        _db.execute('''
          ALTER TABLE notebook ADD COLUMN annotation TEXT;
          CREATE TABLE preference (setting TEXT PRIMARY KEY NOT NULL, value INTEGER NOT NULL);
        ''');
      }
      if (version < 3) {
        _db.execute('''
          CREATE TABLE IF NOT EXISTS string_preference (
            setting TEXT PRIMARY KEY NOT NULL,
            value TEXT NOT NULL
          );
        ''');
      }
      _db.execute('PRAGMA user_version = 3');
    });
  }

  @override
  ProgressSnapshot? loadProgress(BookKey book) {
    final identity = [book.bookId, book.version];
    final rows = _db.select(
      'SELECT position_ms, revision, updated_at FROM progress WHERE book_id = ? AND version = ?',
      identity,
    );
    if (rows.isEmpty) return null;
    final ranges = _db.select('''
      SELECT start_ms, end_ms FROM played_range WHERE book_id = ? AND version = ?
      ORDER BY start_ms
    ''', identity);
    return ProgressSnapshot(
      positionMs: rows.single['position_ms'] as int,
      revision: rows.single['revision'] as int,
      updatedAt: rows.single['updated_at'] as int,
      ranges: ranges.map(
        (row) => (startMs: row['start_ms'] as int, endMs: row['end_ms'] as int),
      ),
    );
  }

  @override
  void saveProgress(BookKey book, ProgressSnapshot snapshot) =>
      _transaction(() {
        final identity = [book.bookId, book.version];
        _db.execute(
          '''
      INSERT INTO progress (book_id, version, position_ms, revision, updated_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(book_id, version) DO UPDATE SET
        position_ms = excluded.position_ms, revision = excluded.revision,
        updated_at = excluded.updated_at
      WHERE excluded.revision > progress.revision
      ''',
          [
            ...identity,
            snapshot.positionMs,
            snapshot.revision,
            snapshot.updatedAt ?? DateTime.now().millisecondsSinceEpoch,
          ],
        );
        if (_db.updatedRows == 0) return;
        _db.execute(
          'DELETE FROM played_range WHERE book_id = ? AND version = ?',
          identity,
        );
        for (final range in snapshot.ranges) {
          _db.execute(
            'INSERT INTO played_range (book_id, version, start_ms, end_ms) VALUES (?, ?, ?, ?)',
            [...identity, range.startMs, range.endMs],
          );
        }
      });

  void saveNote(NotebookEntry entry) => _transaction(() {
    _db.execute(
      '''
      INSERT INTO notebook (id, book_id, version, kind, user_text, answer,
        chapter_label, anchor_ms, cutoff_ms, created_at, edited_at, annotation)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        entry.id,
        entry.book.bookId,
        entry.book.version,
        entry.kind.name,
        entry.userText,
        entry.answer,
        entry.chapterLabel,
        entry.anchorMs,
        entry.cutoffMs,
        entry.createdAt,
        entry.editedAt,
        entry.annotation,
      ],
    );
    for (final source in entry.sources) {
      _db.execute(
        '''
        INSERT INTO notebook_source (entry_id, passage_id, chapter_label, start_ms, end_ms)
        VALUES (?, ?, ?, ?, ?)
        ''',
        [
          entry.id,
          source.passageId,
          source.chapterLabel,
          source.startMs,
          source.endMs,
        ],
      );
    }
  });

  NotebookPage notebook(BookKey book, int cutoffMs) {
    final identity = [book.bookId, book.version];
    final rows = _db.select(
      '''
      SELECT * FROM notebook AS n
      WHERE n.book_id = ? AND n.version = ? AND n.anchor_ms <= ?
        AND NOT EXISTS (
          SELECT 1 FROM notebook_source AS s WHERE s.entry_id = n.id AND s.end_ms > ?
        )
      ORDER BY n.created_at DESC, n.rowid DESC
      ''',
      [...identity, cutoffMs, cutoffMs],
    );
    final counts = _db
        .select(
          '''
      SELECT COUNT(CASE WHEN version = ? THEN 1 END) AS current,
        COUNT(CASE WHEN version <> ? THEN 1 END) AS older
      FROM notebook WHERE book_id = ?
      ''',
          [book.version, book.version, book.bookId],
        )
        .single;
    return (
      entries: rows.map(_entry).toList(growable: false),
      hiddenCount: (counts['current'] as int) - rows.length,
      olderCount: counts['older'] as int,
    );
  }

  List<NotebookEntry> olderNotes(BookKey book) => _db
      .select(
        '''
    SELECT * FROM notebook WHERE book_id = ? AND version <> ?
    ORDER BY created_at DESC, rowid DESC
    ''',
        [book.bookId, book.version],
      )
      .map(_entry)
      .toList(growable: false);

  NotebookEntry _entry(Row row) {
    final id = row['id'] as String;
    final sources = _db.select(
      'SELECT * FROM notebook_source WHERE entry_id = ? ORDER BY start_ms, passage_id',
      [id],
    );
    return NotebookEntry(
      id: id,
      book: (
        bookId: row['book_id'] as String,
        version: row['version'] as String,
      ),
      kind: NoteKind.values.byName(row['kind'] as String),
      chapterLabel: row['chapter_label'] as String,
      anchorMs: row['anchor_ms'] as int,
      cutoffMs: row['cutoff_ms'] as int,
      createdAt: row['created_at'] as int,
      editedAt: row['edited_at'] as int,
      userText: row['user_text'] as String?,
      answer: row['answer'] as String?,
      annotation: row['annotation'] as String?,
      sources: sources
          .map(
            (source) => (
              passageId: source['passage_id'] as String,
              chapterLabel: source['chapter_label'] as String,
              startMs: source['start_ms'] as int,
              endMs: source['end_ms'] as int,
            ),
          )
          .toList(growable: false),
    );
  }

  void editNote(NotebookEntry entry, String text, int editedAt) {
    const personal = {NoteKind.personal, NoteKind.theory};
    final field = personal.contains(entry.kind) ? 'user_text' : 'annotation';
    _db.execute(
      'UPDATE notebook SET $field = ?, edited_at = ? WHERE id = ? AND book_id = ? AND version = ?',
      [text, editedAt, entry.id, entry.book.bookId, entry.book.version],
    );
  }

  void deleteNote(NotebookEntry entry) => _db.execute(
    'DELETE FROM notebook WHERE id = ? AND book_id = ? AND version = ?',
    [entry.id, entry.book.bookId, entry.book.version],
  );

  bool get rewindEnabled => _readPreference('rewind') ?? false;

  void setRewindEnabled(bool value) => _writePreference('rewind', value);

  // Keep the existing preference key when the wake word changes.
  bool get wakeEnabled => _readPreference('hey_genie') ?? false;

  void setWakeEnabled(bool value) => _writePreference('hey_genie', value);

  bool? get nightMode => _readPreference('night_mode');

  void setNightMode(bool value) => _writePreference('night_mode', value);

  static const supportedResponseLanguages = <({String code, String label})>[
    (code: 'en', label: 'English (default)'),
    (code: 'hi', label: 'Hindi (हिन्दी)'),
    (code: 'es', label: 'Spanish (Español)'),
    (code: 'fr', label: 'French (Français)'),
    (code: 'de', label: 'German (Deutsch)'),
    (code: 'ta', label: 'Tamil (தமிழ்)'),
    (code: 'bn', label: 'Bengali (বাংলা)'),
    (code: 'ja', label: 'Japanese (日本語)'),
  ];

  String get preferredLanguage {
    final row = _db.select('SELECT value FROM preference WHERE setting = ?', [
      'response_language',
    ]).firstOrNull;
    final index = row == null ? 0 : row['value'] as int;
    if (index < 0 || index >= supportedResponseLanguages.length) return 'en';
    return supportedResponseLanguages[index].code;
  }

  void setPreferredLanguage(String code) {
    final index = supportedResponseLanguages.indexWhere((l) => l.code == code);
    _db.execute(
      'INSERT OR REPLACE INTO preference (setting, value) VALUES (?, ?)',
      ['response_language', index < 0 ? 0 : index],
    );
  }

  String get serverHost {
    final row = _db.select(
      'SELECT value FROM string_preference WHERE setting = ?',
      ['server_host'],
    ).firstOrNull;
    return (row?['value'] as String?) ?? '';
  }

  void setServerHost(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _db.execute(
        'DELETE FROM string_preference WHERE setting = ?',
        ['server_host'],
      );
    } else {
      _db.execute(
        'INSERT OR REPLACE INTO string_preference (setting, value) VALUES (?, ?)',
        ['server_host', trimmed],
      );
    }
  }

  bool? _readPreference(String setting) {
    final row = _db.select('SELECT value FROM preference WHERE setting = ?', [
      setting,
    ]).firstOrNull;
    return row == null ? null : row['value'] == 1;
  }

  void _writePreference(String setting, bool value) => _db.execute(
    'INSERT OR REPLACE INTO preference (setting, value) VALUES (?, ?)',
    [setting, value ? 1 : 0],
  );
}
