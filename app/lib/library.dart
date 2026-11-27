import 'dart:convert';

import 'package:crypto/crypto.dart';

typedef BookKey = ({String bookId, String version});

final class Chapter {
  const Chapter(this.id, this.label, this.startMs);

  final String id;
  final String label;
  final int startMs;
}

typedef PassageTiming = ({String id, String chapterId, int startMs, int endMs});

final class Book {
  const Book({
    required this.key,
    required this.fingerprint,
    required this.title,
    required this.author,
    required this.narrator,
    required this.durationMs,
    required this.audioAsset,
    required this.chapters,
    required this.passages,
  });

  final BookKey key;
  final String fingerprint;
  final String title;
  final String author;
  final String narrator;
  final int durationMs;
  final String audioAsset;
  final List<Chapter> chapters;
  final Map<String, PassageTiming> passages;

  Chapter chapterAt(int positionMs) =>
      chapters.lastWhere((chapter) => chapter.startMs <= positionMs);

  Chapter chapterById(String id) =>
      chapters.firstWhere((chapter) => chapter.id == id);
}

const libraryAssetPath = 'assets/library';
final _filenamePattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]+$');

String _asset(Object? name) {
  if (name is! String || !_filenamePattern.hasMatch(name)) {
    throw const FormatException('Invalid library asset name');
  }
  return '$libraryAssetPath/$name';
}

Future<List<Book>> loadLibrary(
  Future<String> Function(String asset) readAsset,
) async {
  final catalog = jsonDecode(
    await readAsset('$libraryAssetPath/catalog.json'),
  ) as List<dynamic>;
  final books = <Book>[];
  final seen = <String>{};
  for (final raw in catalog.cast<Map<String, dynamic>>()) {
    final id = raw['book_id'] as String;
    final version = raw['package_version'] as String;
    final fingerprint = raw['manifest_fingerprint'] as String;
    final duration = raw['duration_ms'] as int;
    final encodedManifest = await readAsset(_asset(raw['package_location']));
    final manifest = jsonDecode(encodedManifest) as Map<String, dynamic>;
    if (!seen.add(id) ||
        duration <= 0 ||
        fingerprint !=
            sha256.convert(utf8.encode(encodedManifest)).toString() ||
        manifest['book_id'] != id ||
        manifest['package_version'] != version ||
        manifest['duration_ms'] != duration) {
      throw const FormatException(
        'Catalog and audiobook manifest do not match',
      );
    }
    final chapters = (manifest['chapters'] as List)
        .cast<Map<String, dynamic>>()
        .map((row) {
          return Chapter(
            row['chapter_id'] as String,
            row['label'] as String,
            row['start_ms'] as int,
          );
        })
        .toList(growable: false);
    if (chapters.isEmpty || chapters.first.startMs != 0) {
      throw const FormatException('Missing opening chapter');
    }
    final chapterEnds = <String, int>{};
    for (var index = 0; index < chapters.length; index++) {
      final chapter = chapters[index];
      final end = index + 1 == chapters.length
          ? duration
          : chapters[index + 1].startMs;
      if (chapterEnds.containsKey(chapter.id) || chapter.startMs >= end) {
        throw const FormatException('Invalid chapter boundaries');
      }
      chapterEnds[chapter.id] = end;
    }
    final passages = <String, PassageTiming>{};
    var previousEnd = 0;
    for (final row
        in (manifest['passages'] as List).cast<Map<String, dynamic>>()) {
      final passage = (
        id: row['passage_id'] as String,
        chapterId: row['chapter_id'] as String,
        startMs: row['start_ms'] as int,
        endMs: row['end_ms'] as int,
      );
      if (passages.containsKey(passage.id) ||
          passage.startMs < previousEnd ||
          passage.endMs <= passage.startMs ||
          !chapterEnds.containsKey(passage.chapterId) ||
          passage.endMs > chapterEnds[passage.chapterId]! ||
          chapterFor(chapters, passage.startMs).id != passage.chapterId) {
        throw const FormatException('Invalid passage timing');
      }
      passages[passage.id] = passage;
      previousEnd = passage.endMs;
    }
    books.add(
      Book(
        key: (bookId: id, version: version),
        fingerprint: fingerprint,
        title: raw['title'] as String,
        author: raw['author'] as String,
        narrator: raw['narrator'] as String,
        durationMs: duration,
        audioAsset: _asset(raw['audio']),
        chapters: List.unmodifiable(chapters),
        passages: Map.unmodifiable(passages),
      ),
    );
  }
  return List.unmodifiable(books);
}

Chapter chapterFor(List<Chapter> chapters, int positionMs) =>
    chapters.lastWhere((chapter) => chapter.startMs <= positionMs);
