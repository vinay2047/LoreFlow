import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'help_identity.dart';
import 'library.dart';
import 'local_data.dart';

const _configuredDemoHost = String.fromEnvironment('LOREFLOW_DEMO_HOST');
const demoServiceHost = _configuredDemoHost != ''
    ? _configuredDemoHost
    : (bool.fromEnvironment('LOREFLOW_USB_DEMO') ? '127.0.0.1' : '10.0.2.2');

enum HelpMode {
  question('question', NoteKind.question),
  recent('recap_recent', NoteKind.recapRecent),
  story('recap_story', NoteKind.recapStory);

  const HelpMode(this.wireName, this.noteKind);
  final String wireName;
  final NoteKind noteKind;
}

enum HelpOutcome { answer, clarification, insufficientEvidence }

final class HelpInput {
  const HelpInput(
    this.identity,
    this.mode, {
    this.question,
    this.clarification,
    this.voice = false,
    this.graphEntities = const [],
    this.responseLanguage,
  });

  final HelpRequestIdentity identity;
  final HelpMode mode;
  final String? question;
  final String? clarification;
  final bool voice;
  final List<String> graphEntities;
  final String? responseLanguage;

  Map<String, Object> toJson() => {
    'request_id': identity.requestId,
    'book_id': identity.bookId,
    'package_version': identity.packageVersion,
    'manifest_fingerprint': identity.manifestFingerprint,
    'cutoff_ms': identity.cutoffMs,
    'mode': mode.wireName,
    if (voice) 'voice': true,
    if (question case final question?) 'question': question,
    if (clarification case final clarification?) 'clarification': clarification,
    if (graphEntities.isNotEmpty) 'graph_entities': graphEntities,
    if (responseLanguage case final lang?) 'response_language': lang,
  };
}

final class HelpResult {
  const HelpResult({
    required this.outcome,
    required this.text,
    this.sources = const [],
    this.options = const [],
    this.responseLanguage = 'en',
  });

  final HelpOutcome outcome;
  final String text;
  final List<NoteSource> sources;
  final List<String> options;
  final String responseLanguage;
}

final class HelpException implements Exception {
  const HelpException(this.message);
  final String message;
}

typedef HelpCall = ({
  Future<Map<String, dynamic>> result,
  void Function() cancel,
});

abstract interface class HelpTransport {
  HelpCall submit(HelpInput input);
}

final class DeviceHelpTransport implements HelpTransport {
  const DeviceHelpTransport(
    this.endpoint, {
    String Function()? hostResolver,
  }) : _hostResolver = hostResolver;

  DeviceHelpTransport.forDemo({
    required bool debugBuild,
    String Function()? hostResolver,
  }) : this(
         (debugBuild || _configuredDemoHost != '')
             ? Uri.http('$demoServiceHost:8000', '/v1/help')
             : null,
         hostResolver: hostResolver,
       );

  final Uri? endpoint;
  final String Function()? _hostResolver;

  Uri? _resolveEndpoint() {
    final custom = _hostResolver?.call().trim() ?? '';
    if (custom.isNotEmpty) return Uri.http('$custom:8000', '/v1/help');
    return endpoint;
  }

  @override
  HelpCall submit(HelpInput input) {
    final endpoint = _resolveEndpoint();
    if (endpoint == null) {
      return (
        result: Future.error(
          const HelpException('Connect the demo build to use story help.'),
        ),
        cancel: () {},
      );
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    return (
      result: _send(client, endpoint, input).timeout(
        const Duration(seconds: 21),
        onTimeout: () {
          client.close(force: true);
          throw const HelpException('Story help took too long. Try again.');
        },
      ),
      cancel: () => client.close(force: true),
    );
  }

  Future<Map<String, dynamic>> _send(
    HttpClient client,
    Uri endpoint,
    HelpInput input,
  ) async {
    try {
      final request = await client.postUrl(endpoint);
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(input.toJson()));
      final response = await request.close();
      switch (response.statusCode) {
        case 200:
          final body = await utf8.decoder.bind(response).join();
          return jsonDecode(body) as Map<String, dynamic>;
        case 409:
          throw const HelpException(
            'Use a matching audiobook package on the demo computer.',
          );
        case 504:
          throw const HelpException('Story help took too long. Try again.');
        case 503:
          throw const HelpException(
            'Story help is busy or unavailable. Try again.',
          );
        default:
          throw const HelpException('Story help is unavailable. Try again.');
      }
    } on SocketException {
      throw const HelpException(
        'Connect to the demo computer to use story help.',
      );
    } on HttpException {
      throw const HelpException(
        'The connection to story help was interrupted.',
      );
    } finally {
      client.close(force: true);
    }
  }
}

HelpRequestIdentity echoedIdentity(Map<String, dynamic> answer) => (
  requestId: answer['request_id'] as String,
  bookId: answer['book_id'] as String,
  packageVersion: answer['package_version'] as String,
  manifestFingerprint: answer['manifest_fingerprint'] as String,
  cutoffMs: answer['cutoff_ms'] as int,
);

HelpResult checkedResult(Map<String, dynamic> answer, Book book, int cutoff) {
  final text = answer['text'] as String;
  if (text.trim().isEmpty) throw const FormatException('Empty help result');
  final sources = <NoteSource>[];
  final seen = <String>{};
  for (final raw in (answer['sources'] as List).cast<Map<String, dynamic>>()) {
    final passage = _eligible(book, raw['passage_id'] as String, cutoff);
    if (!seen.add(passage.id) ||
        raw['chapter_id'] != passage.chapterId ||
        raw['start_ms'] != passage.startMs ||
        raw['end_ms'] != passage.endMs) {
      throw const FormatException('Invalid source metadata');
    }
    sources.add((
      passageId: passage.id,
      chapterLabel: book.chapterById(passage.chapterId).label,
      startMs: passage.startMs,
      endMs: passage.endMs,
    ));
  }
  final responseLanguage =
      (answer['response_language'] as String?)?.trim().toLowerCase() ?? 'en';
  switch (answer['outcome']) {
    case 'answer' when sources.isNotEmpty:
      return HelpResult(
        outcome: HelpOutcome.answer,
        text: text,
        sources: List.unmodifiable(sources),
        responseLanguage: responseLanguage,
      );
    case 'insufficient_evidence' when sources.isEmpty:
      return const HelpResult(
        outcome: HelpOutcome.insufficientEvidence,
        text: "I couldn't find an answer in the story so far.",
      );
    case 'clarify' when sources.isEmpty:
      final options = (answer['options'] as List).cast<Map<String, dynamic>>();
      if (options.length < 2 || options.length > 3) break;
      final labels = <String>[];
      for (final option in options) {
        final label = option['label'] as String;
        final ids = (option['source_ids'] as List).cast<String>();
        if (label.trim().isEmpty ||
            label.runes.length > 120 ||
            ids.isEmpty ||
            labels.any(
              (existing) => existing.toLowerCase() == label.toLowerCase(),
            )) {
          throw const FormatException('Invalid clarification option');
        }
        for (final id in ids) {
          _eligible(book, id, cutoff);
        }
        labels.add(label);
      }
      return HelpResult(
        outcome: HelpOutcome.clarification,
        text: 'Which one did you mean?',
        options: List.unmodifiable(labels),
      );
  }
  throw const FormatException('Invalid help outcome');
}

PassageTiming _eligible(Book book, String id, int cutoff) {
  final passage = book.passages[id];
  if (passage == null || passage.endMs > cutoff) {
    throw const FormatException('Ineligible help source');
  }
  return passage;
}
