import 'dart:async';

import 'package:loreflow/help_client.dart';
import 'package:loreflow/help_session.dart';
import 'package:loreflow/library.dart';
import 'package:loreflow/local_data.dart';
import 'package:loreflow/playback.dart';
import 'package:loreflow/played_history.dart';
import 'package:test/test.dart';

const sample = Book(
  key: (bookId: 'a', version: '1'),
  fingerprint: 'package-a',
  title: 'Sample',
  author: 'Writer',
  narrator: 'Reader',
  durationMs: 20000,
  audioAsset: 'sample.mp3',
  chapters: [Chapter('c1', 'Chapter 1', 0)],
  passages: {
    'p1': (id: 'p1', chapterId: 'c1', startMs: 0, endMs: 1500),
    'p2': (id: 'p2', chapterId: 'c1', startMs: 1500, endMs: 8000),
  },
);

class MemoryProgress implements ProgressStorage {
  final progress = <BookKey, ProgressSnapshot>{};

  @override
  ProgressSnapshot? loadProgress(BookKey book) => progress[book];

  @override
  void saveProgress(BookKey book, ProgressSnapshot snapshot) {
    progress[book] = snapshot;
  }
}

class FakeNarration implements Narration, WakePhrase {
  final controller = StreamController<PlaybackReport>.broadcast();
  final commands = <String>[];
  var position = 0;
  var sequence = 0;
  var isPlaying = false;
  var current = 'session-a';
  var ranges = <PlayedRange>[];
  Completer<void>? settleSeek;
  int? wakeRun;

  @override
  Stream<PlaybackReport> get events => controller.stream;

  @override
  Stream<WakeEvent> get wakeEvents => const Stream.empty();

  @override
  Future<void> requestWakePermission() async {}

  @override
  Future<void> configureWake(
    String sessionId, {
    required bool enabled,
    required bool visible,
  }) async {}

  @override
  Future<PlaybackReport?> pauseForWake(String sessionId, int run) async {
    if (sessionId != current || run != wakeRun || !isPlaying) return null;
    return pause(sessionId, forHelp: true);
  }

  PlaybackReport _report(PlaybackCause cause, {bool wasPlaying = false}) =>
      PlaybackReport(
        sessionId: current,
        sequence: ++sequence,
        positionMs: position,
        playing: isPlaying,
        cause: cause,
        ranges: List.of(ranges),
        wasPlaying: wasPlaying,
      );

  void confirmed(int playhead, List<PlayedRange> intervals) {
    position = playhead;
    ranges = intervals;
    controller.add(_report(PlaybackCause.tick));
  }

  void interrupt() {
    isPlaying = false;
    controller.add(_report(PlaybackCause.interrupted));
  }

  @override
  Future<PlaybackReport> open(
    Book book,
    String sessionId,
    int positionMs,
  ) async {
    current = sessionId;
    position = positionMs;
    ranges = [];
    isPlaying = false;
    return _report(PlaybackCause.opened);
  }

  @override
  Future<PlaybackReport> pause(String sessionId, {bool forHelp = false}) async {
    wakeRun = null;
    commands.add(forHelp ? 'helpPause' : 'pause');
    final wasPlaying = isPlaying;
    isPlaying = false;
    return _report(PlaybackCause.paused, wasPlaying: wasPlaying);
  }

  @override
  Future<PlaybackReport> play(
    String sessionId, {
    bool automatic = false,
  }) async {
    commands.add(automatic ? 'autoPlay' : 'play');
    isPlaying = true;
    return _report(PlaybackCause.started);
  }

  @override
  Future<PlaybackReport> seek(
    String sessionId,
    int positionMs, {
    bool automatic = false,
  }) async {
    commands.add(automatic ? 'rewind' : 'seek');
    wakeRun = null;
    await settleSeek?.future;
    position = positionMs;
    return _report(automatic ? PlaybackCause.autoSeek : PlaybackCause.seek);
  }

  @override
  Future<PlaybackReport> close(String sessionId) async {
    commands.add('close');
    isPlaying = false;
    return _report(PlaybackCause.closed);
  }
}

class FakeSpeech implements PhoneSpeech {
  FakeSpeech(this.commands);
  final List<String> commands;
  final captures = <Completer<String?>>[];
  final captureReadiness = <void Function()>[];
  final utterances = <({String id, String text, Completer<bool> completion})>[];

  @override
  Future<String?> capture(
    String playerSession, {
    required void Function() onReady,
  }) {
    commands.add('capture');
    captureReadiness.add(onReady);
    final completion = Completer<String?>();
    captures.add(completion);
    return completion.future;
  }

  @override
  Future<bool> speak(
    String playerSession,
    String utteranceId,
    String text, {
    String language = 'en',
  }) {
    commands.add('speak');
    final completion = Completer<bool>();
    utterances.add((id: utteranceId, text: text, completion: completion));
    return completion.future;
  }

  @override
  Future<void> stopCapture() async => commands.add('stopCapture');

  @override
  Future<void> cancel({bool keepFocus = false}) async =>
      commands.add('stopVoice');
}

class PendingHelp {
  PendingHelp(this.input);
  final HelpInput input;
  final result = Completer<Map<String, dynamic>>();
  var cancelled = false;

  void command(String mode, {int? seconds}) => result.complete({
    ...input.toJson(),
    'outcome': 'command',
    'resolved_mode': mode,
    if (seconds != null) 'seek_seconds': seconds,
  });

  void answer({
    String? wrong,
    bool ambiguous = false,
    bool future = false,
    String? resolvedMode,
    bool legacyBackend = false,
  }) {
    final body = input.toJson()
      ..remove('question')
      ..remove('clarification')
      ..remove('mode');
    if (wrong != null) body[wrong] = wrong == 'cutoff_ms' ? 123 : 'wrong';
    result.complete({
      ...body,
      if (input.voice && !legacyBackend)
        'resolved_mode': resolvedMode ?? 'question',
      'text': 'The checked answer.',
      'outcome': ambiguous ? 'clarify' : 'answer',
      'sources': ambiguous
          ? []
          : [
              {
                'passage_id': future ? 'p2' : 'p1',
                'chapter_id': 'c1',
                'start_ms': future ? 1500 : 0,
                'end_ms': future ? 8000 : 1500,
              },
            ],
      if (ambiguous)
        'options': [
          {
            'label': 'Mara',
            'source_ids': ['p1'],
          },
          {
            'label': 'Rhea',
            'source_ids': ['p1'],
          },
        ],
    });
  }
}

class FakeTransport implements HelpTransport {
  final calls = <PendingHelp>[];

  @override
  HelpCall submit(HelpInput input) {
    final pending = PendingHelp(input);
    calls.add(pending);
    return (
      result: pending.result.future,
      cancel: () => pending.cancelled = true,
    );
  }
}

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  late MemoryProgress storage;
  late FakeNarration audio;
  late PlaybackSession playback;
  late FakeSpeech speech;
  late FakeTransport service;
  late HelpSession help;
  late bool rewind;
  late List<HelpTurn> saved;
  late int id;

  setUp(() async {
    storage = MemoryProgress();
    audio = FakeNarration();
    playback = PlaybackSession(
      book: sample,
      id: 'session-a',
      narration: audio,
      progress: ProgressRepository(storage),
    );
    speech = FakeSpeech(audio.commands);
    service = FakeTransport();
    rewind = false;
    saved = [];
    id = 0;
    help = HelpSession(
      playback: playback,
      speech: speech,
      transport: service,
      rewind: () => rewind,
      saveAnswer: (turn) {
        saved.add(turn);
        turn.saved = true;
      },
      identity: () => 'r${++id}',
    );
    await playback.open();
  });

  tearDown(() async {
    await help.close();
    await playback.close();
    await audio.controller.close();
  });

  Future<void> at(int position, {bool playing = true}) async {
    if (playing) await playback.play();
    audio.confirmed(position, [(startMs: 0, endMs: position)]);
    await flush();
  }

  Future<void> voiceCommand(
    String transcript,
    String mode, {
    int? seconds,
  }) async {
    audio.wakeRun = 21;
    final voice = help.ask(wakeRun: 21);
    await flush();
    speech.captures.last.complete(transcript);
    await flush();
    service.calls.last.command(mode, seconds: seconds);
    await voice;
  }

  test('voice seek uses the paused anchor and preserves normal playback boundaries', () async {
    await at(13000);
    await voiceCommand('Rewind ten seconds', 'seek_relative', seconds: -10);
    expect(playback.positionMs, 3000);
    expect(playback.isPlaying, isTrue);
      expect(audio.commands.last, 'play');
    expect(help.turn, isNull);

    await voiceCommand(
      'Skip ahead eleven seconds',
      'seek_relative',
      seconds: 11,
    );
    expect(playback.positionMs, 14000);
    expect(playback.isPlaying, isTrue);
    expect(speech.utterances, isEmpty);

    await voiceCommand('Go forward a minute', 'seek_relative', seconds: 60);
    expect(playback.positionMs, sample.durationMs);
    expect(playback.isPlaying, isFalse);
  });

  test('voice save restores and saves the previous answer once', () async {
    await at(7000);
    audio.wakeRun = 19;
    final ask = help.ask(wakeRun: 19);
    await flush();
    speech.captures.last.complete('Who spoke?');
    await flush();
    service.calls.last.answer();
    await flush();
    speech.utterances.single.completion.complete(true);
    await ask;
    final answer = help.turn!;

    await voiceCommand('Keep that answer', 'save_current');
    expect(help.turn, same(answer));
    expect(saved, [answer]);
    expect(saved.single.question, 'Who spoke?');
    expect(playback.positionMs, 7000);
    expect(playback.isPlaying, isTrue);

    await voiceCommand('Bookmark it', 'save_current');
    expect(saved, [answer]);
  });

  test(
    'wake and tap open one turn and wait for recognizer readiness',
    () async {
      await at(3000);
      audio.wakeRun = 19;
      final wake = help.ask(wakeRun: 19);
      await help.ask();
      await flush();

      expect(
        audio.commands.where((command) => command == 'helpPause'),
        hasLength(1),
      );
      expect(help.turn!.cutoffMs, 3000);
      expect(help.turn!.listening, isFalse);
      speech.captureReadiness.single();
      expect(help.turn!.listening, isTrue);
      await help.ask();
      expect(speech.captures, hasLength(1));

      speech.captures.single.complete('Who spoke?');
      await flush();
      expect(service.calls.single.input.identity.cutoffMs, 3000);
      service.calls.single.answer();
      await flush();
      speech.utterances.single.completion.complete(true);
      await wake;
      expect(playback.isPlaying, isTrue);
    },
  );

  test(
    'a detection queued across a seek cannot pause the new position',
    () async {
      await at(3000);
      audio.wakeRun = 19;
      audio.settleSeek = Completer<void>();
      final seek = playback.seek(7000);
      final wake = help.ask(wakeRun: 19);
      await flush();
      audio.settleSeek!.complete();
      await seek;
      await wake;

      expect(playback.isPlaying, isTrue);
      expect(playback.positionMs, 7000);
      expect(help.turn, isNull);
      expect(speech.captures, isEmpty);
    },
  );

  test(
    'a tap already opening Ask takes precedence over a queued detection',
    () async {
      await at(3000);
      audio.wakeRun = 19;
      final tap = help.ask();
      await help.ask(wakeRun: 19);
      await flush();

      expect(speech.captures, hasLength(1));
      speech.captures.single.complete(null);
      await tap;
      expect(help.turn!.phase, HelpPhase.entry);
    },
  );

  test('settles a seek and pauses before capture, then submits one final transcript', () async {
    await at(3000);
    audio.settleSeek = Completer<void>();
    final seek = playback.seek(7000);
    await flush();
    final ask = help.ask();
    await flush();
    expect(speech.captures, isEmpty);
    audio.settleSeek!.complete();
    await seek;
    await flush();
    expect(
      audio.commands.indexOf('seek'),
      lessThan(audio.commands.indexOf('helpPause')),
    );
    expect(
      audio.commands.indexOf('helpPause'),
      lessThan(audio.commands.indexOf('capture')),
    );
    await help.stopCapture();
    speech.captures.single.complete('  Who spoke?  ');
    await flush();
    expect(service.calls.single.input.question, 'Who spoke?');
    expect(service.calls.single.input.identity.cutoffMs, 7000);
    expect(help.turn!.anchorMs, 7000);
    service.calls.single.answer();
    await flush();
    expect(speech.utterances.single.text, help.turn!.result!.text);
    speech.utterances.single.completion.complete(true);
    await ask;
    expect(audio.commands.last, 'autoPlay');
  });

  test(
    'Hey Bramble speaks a recap at the paused playhead and resumes narration',
    () async {
      await at(7000);
      audio.wakeRun = 7;
      final voice = help.ask(wakeRun: 7);
      await flush();
      speech.captures.single.complete('Give me the story so far.');
      await flush();
      final call = service.calls.single;
      expect(call.input.toJson()['voice'], isTrue);
      expect(call.input.identity.cutoffMs, 7000);
      call.answer(resolvedMode: 'recap_story');
      await flush();
      expect(help.turn!.mode, HelpMode.story);
      expect(speech.utterances.single.text, help.turn!.result!.text);
      speech.utterances.single.completion.complete(true);
      await voice;
      expect(audio.commands.last, 'autoPlay');
    },
  );

  test(
    'a stale backend explains why voice help failed and can be retried',
    () async {
      await at(7000);
      audio.wakeRun = 7;
      final voice = help.ask(wakeRun: 7);
      await flush();
      speech.captures.single.complete('Give me the story so far.');
      await flush();
      service.calls.single.answer(legacyBackend: true);
      await voice;
      expect(help.turn!.phase, HelpPhase.failed);
      expect(
        help.turn!.notice,
        'Restart the story help service on the demo computer, then retry.',
      );
      expect(speech.utterances, isEmpty);

      final retry = help.retry();
      await flush();
      final call = service.calls.last;
      expect(call.input.voice, isTrue);
      expect(call.input.identity.cutoffMs, 7000);
      call.answer(resolvedMode: 'recap_story');
      await flush();
      speech.utterances.single.completion.complete(true);
      await retry;
      expect(help.turn!.mode, HelpMode.story);
      expect(audio.commands.last, 'autoPlay');
    },
  );

  test('recap uses the seek position before Play and excludes later sources after rewind', () async {
    await help.seek(8000);
    expect(audio.ranges, isEmpty);
    final story = help.recap(HelpMode.story);
    await flush();
    expect(service.calls.single.input.identity.cutoffMs, 8000);
    service.calls.single.answer(future: true);
    await flush();
    speech.utterances.single.completion.complete(true);
    await story;
    expect(help.turn!.result!.sources.single.passageId, 'p2');

    await help.seek(7999);
    expect(help.turn, isNull);
    final recent = help.recap(HelpMode.recent);
    await flush();
    expect(service.calls.last.input.identity.cutoffMs, 7999);
    service.calls.last.answer(future: true);
    await recent;
    expect(help.turn!.result, isNull);
    expect(speech.utterances, hasLength(1));
  });

  test(
    'retry and one clarification use new IDs at the frozen cutoff',
    () async {
      await at(3500, playing: false);
      await help.ask(typed: true);
      final first = help.submitText('Who put it there?');
      await flush();
      service.calls[0].result.completeError(const HelpException('Retry.'));
      await first;
      final retry = help.retry();
      await flush();
      service.calls[1].answer(ambiguous: true);
      await retry;
      expect(help.turn!.result!.options, ['Mara', 'Rhea']);
      final clarify = help.clarify('Mara');
      await flush();
      final requests = service.calls.map((call) => call.input).toList();
      expect(
        requests.map((input) => input.identity.requestId).toSet().length,
        3,
      );
      expect(requests.map((input) => input.identity.cutoffMs).toSet(), {3500});
      expect(requests.last.question, requests.first.question);
      expect(requests.last.clarification, 'Mara');
      service.calls[2].answer();
      await flush();
      speech.utterances.single.completion.complete(true);
      await clarify;
      expect(playback.isPlaying, isFalse);
    },
  );

  test('Play invalidates capture and stale HTTP or speech cannot resume after interruption', () async {
    await at(3000);
    final capture = help.ask();
    await flush();
    await help.play();
    speech.captures.single.complete('stale transcript');
    await capture;
    expect(service.calls, isEmpty);

    await help.ask(typed: true);
    final question = help.submitText('Question');
    await flush();
    audio.interrupt();
    await flush();
    expect(service.calls.first.cancelled, isTrue);
    service.calls.first.answer();
    await question;
    expect(help.turn, isNull);
    expect(speech.utterances, isEmpty);

    await help.play();
    await help.ask(typed: true);
    final speaking = help.submitText('Question');
    await flush();
    service.calls.last.answer();
    await flush();
    await help.seek(0);
    speech.utterances.single.completion.complete(true);
    await speaking;
    expect(help.turn, isNull);
    expect(audio.commands, isNot(contains('autoPlay')));
  });

  test(
    'a replacement, cancellation and closed player reject old completions',
    () async {
      await at(2500);
      await help.ask(typed: true);
      final first = help.submitText('First');
      await flush();
      final second = help.submitText('Second');
      await flush();
      service.calls[0].answer();
      await first;
      expect(speech.utterances, isEmpty);
      await help.cancel();
      service.calls[1].answer();
      await second;
      expect(help.turn, isNull);

      await help.ask(typed: true);
      final third = help.submitText('Old player');
      await flush();
      await help.close();
      await playback.close();
      service.calls[2].answer();
      await third;
      expect(speech.utterances, isEmpty);
      expect(storage.loadProgress(sample.key)!.positionMs, 2500);
      audio.confirmed(12000, [(startMs: 0, endMs: 12000)]);
      await flush();
      expect(storage.loadProgress(sample.key)!.positionMs, 2500);
    },
  );

  test(
    'invalid sources and identity never appear as readable or spoken content',
    () async {
      await at(3000, playing: false);
      await help.ask(typed: true);
      for (final field in [
        'request_id',
        'book_id',
        'package_version',
        'manifest_fingerprint',
        'cutoff_ms',
        null,
      ]) {
        final pending = help.submitText('Who spoke?');
        await flush();
        service.calls.last.answer(wrong: field, future: field == null);
        await pending;
        expect(help.turn!.result, isNull);
        expect(help.turn!.phase, HelpPhase.failed);
        expect(speech.utterances, isEmpty);
      }
    },
  );

  test(
    'auto rewind preserves history and hides answer until the original cutoff',
    () async {
      rewind = true;
      await at(7100);
      await help.ask(typed: true);
      final question = help.submitText('Who spoke?');
      await flush();
      service.calls.single.answer();
      await flush();
      speech.utterances.single.completion.complete(true);
      await question;
      expect(
        audio.commands,
        containsAllInOrder(['speak', 'rewind', 'autoPlay']),
      );
      expect(playback.positionMs, 2100);
      expect(help.turn, isNull);
      audio.confirmed(7099, [(startMs: 0, endMs: 7100)]);
      await flush();
      expect(help.turn, isNull);
      audio.confirmed(7100, [(startMs: 0, endMs: 7100)]);
      await flush();
      expect(help.turn!.result!.text, 'The checked answer.');
      audio.confirmed(7500, [(startMs: 0, endMs: 7500)]);
      await flush();
      await help.useText();
      expect(help.turn!.anchorMs, 7500);
      expect(help.turn!.cutoffMs, 7500);
    },
  );

  test('text-only help, blank input and lifecycle cancellation leave narration paused', () async {
    await at(2500);
    await help.ask(typed: true);
    await help.submitText('   ');
    expect(service.calls, isEmpty);
    final first = help.submitText('First');
    await flush();
    service.calls[0].answer();
    await flush();
    speech.utterances[0].completion.complete(false);
    await first;
    expect(playback.isPlaying, isFalse);

    await help.play();
    final capture = help.ask();
    await flush();
    await help.background();
    speech.captures.single.complete('Late');
    await capture;
    expect(help.turn, isNull);
    expect(playback.isPlaying, isFalse);
  });
  test(
    'device play then pause refreshes the cutoff when editing a result',
    () async {
      await at(3100, playing: false);
      await help.ask(typed: true);
      final submitted = help.submitText('Who spoke?');
      await flush();
      service.calls.single.answer();
      await flush();
      speech.utterances.single.completion.complete(true);
      await submitted;
      await playback.play();
      audio.confirmed(4500, [(startMs: 0, endMs: 4500)]);
      await flush();
      await playback.pause();
      await help.useText();
      expect(help.turn!.cutoffMs, 4500);
    },
  );

  test(
    'Play clears an incomplete clarification before narration starts',
    () async {
      await at(3100, playing: false);
      await help.ask(typed: true);
      final submitted = help.submitText('Who spoke?');
      await flush();
      service.calls.single.answer(ambiguous: true);
      await submitted;
      expect(help.turn!.result!.options, ['Mara', 'Rhea']);
      await help.play();
      await help.clarify('Mara');
      expect(service.calls, hasLength(1));
      expect(help.turn, isNull);
      expect(playback.isPlaying, isTrue);
    },
  );
}
