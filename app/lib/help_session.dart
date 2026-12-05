import 'dart:async';
import 'dart:math';

import 'help_client.dart';
import 'help_identity.dart';
import 'playback.dart';

enum HelpPhase { opening, capture, entry, waiting, speaking, result, failed }

abstract interface class PhoneSpeech {
  Future<String?> capture(
    String playerSession, {
    required void Function() onReady,
  });

  Future<void> stopCapture();

  Future<bool> speak(String playerSession, String utteranceId, String text);

  Future<void> cancel({bool keepFocus = false});
}

String newIdentity() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

final class HelpTurn {
  HelpTurn(this.mode);

  final HelpMode mode;
  var phase = HelpPhase.opening;
  var question = '';
  String? clarification;
  var anchorMs = 0;
  var cutoffMs = 0;
  var ready = false;
  var listening = false;
  var resume = false;
  var resumed = false;
  var allowResume = true;
  HelpResult? result;
  String? notice;
  var saved = false;
}

final class HelpSession {
  HelpSession({
    required this.playback,
    required PhoneSpeech speech,
    required HelpTransport transport,
    required bool Function() rewind,
    String Function() identity = newIdentity,
  }) : _speech = speech,
       _transport = transport,
       _rewind = rewind,
       _identity = identity {
    _playbackEvents = playback.changes.listen(_onPlayback);
  }

  final PlaybackSession playback;
  final PhoneSpeech _speech;
  final HelpTransport _transport;
  final bool Function() _rewind;
  final String Function() _identity;
  final _changes = StreamController<void>.broadcast();
  late final StreamSubscription<PlaybackCause> _playbackEvents;
  HelpTurn? _turn;
  HelpAttempt? _active;
  HelpCall? _call;
  var _operation = 0;
  var _closed = false;

  Stream<void> get changes => _changes.stream;
  HelpTurn? get turn {
    final turn = _turn;
    // A five-second auto-seek can temporarily make a completed answer unsafe to show.
    if (turn?.phase == HelpPhase.result && playback.positionMs < turn!.cutoffMs)
      return null;
    return turn;
  }

  bool get working => switch (_turn?.phase) {
    HelpPhase.opening ||
    HelpPhase.capture ||
    HelpPhase.waiting ||
    HelpPhase.speaking => true,
    _ => false,
  };

  void _notify() {
    if (!_closed) _changes.add(null);
  }

  bool _current(int operation, HelpTurn turn) =>
      !_closed && _operation == operation && identical(_turn, turn);

  Future<void> _stop({bool keepFocus = true}) async {
    _operation++;
    _active = null;
    _call?.cancel();
    _call = null;
    try {
      await _speech.cancel(keepFocus: keepFocus);
    } on Exception {
      // Cancelling a lost platform channel still invalidates this turn.
    }
  }

  Future<void> ask({bool typed = false, int? wakeRun}) {
    if ((wakeRun != null && !playback.isPlaying) || (!typed && working)) {
      return Future.value();
    }
    return _start(HelpMode.question, typed: typed, wakeRun: wakeRun);
  }

  Future<void> recap(HelpMode mode) {
    if (mode == HelpMode.question) throw ArgumentError.value(mode);
    return _start(mode);
  }

  Future<void> _start(
    HelpMode mode, {
    bool typed = false,
    String question = '',
    int? wakeRun,
  }) async {
    if (_closed) return;
    final previous = _turn;
    final stop = _stop(keepFocus: false);
    final operation = _operation;
    final next = HelpTurn(mode)..question = question;
    _turn = next;
    _notify();
    try {
      await stop;
      if (!_current(operation, next)) return;
      final wasPlaying = await playback.pause(forHelp: true, wakeRun: wakeRun);
      if (!_current(operation, next)) return;
      if (wasPlaying == null) {
        _turn = previous;
        _notify();
        return;
      }
      final position = playback.positionMs;
      next
        ..resume = wasPlaying
        ..anchorMs = position
        ..cutoffMs = position
        ..ready = true;
      if (mode != HelpMode.question) {
        await _submit(next);
      } else if (typed) {
        next.phase = HelpPhase.entry;
        _notify();
      } else {
        await _capture(next);
      }
    } on Exception {
      if (_current(operation, next)) {
        next
          ..phase = HelpPhase.failed
          ..notice = 'Playback could not be paused for story help.';
        _notify();
      }
    }
  }

  Future<void> retryVoice() async {
    final turn = _turn;
    if (turn == null || !turn.ready || turn.mode != HelpMode.question) return;
    final stop = _stop();
    final operation = _operation;
    await stop;
    if (_current(operation, turn)) await _capture(turn);
  }

  Future<void> _capture(HelpTurn turn) async {
    final operation = _operation;
    turn
      ..phase = HelpPhase.capture
      ..listening = false
      ..result = null
      ..saved = false
      ..clarification = null
      ..notice = null;
    _notify();
    String? transcript;
    try {
      transcript = await _speech.capture(
        playback.id,
        onReady: () {
          if (_current(operation, turn) && turn.phase == HelpPhase.capture) {
            turn.listening = true;
            _notify();
          }
        },
      );
    } on Exception {
      transcript = null;
    }
    if (!_current(operation, turn)) return;
    if (transcript == null || transcript.trim().isEmpty) {
      turn
        ..phase = HelpPhase.entry
        ..notice =
            'No words captured. Retry the microphone or type your question.'
        ..allowResume = false;
      _notify();
      return;
    }
    await submitText(transcript);
  }

  Future<void> stopCapture() async {
    if (_turn?.phase != HelpPhase.capture) return;
    try {
      await _speech.stopCapture();
    } on Exception {
      await useText();
    }
  }

  Future<void> useText() async {
    final turn = _turn;
    if (turn == null || !turn.ready || turn.mode != HelpMode.question) return;
    if (turn.resumed || playback.isPlaying) {
      await _start(HelpMode.question, typed: true, question: turn.question);
      return;
    }
    final stop = _stop();
    final operation = _operation;
    turn
      ..phase = HelpPhase.entry
      ..result = null
      ..saved = false
      ..clarification = null;
    _notify();
    await stop;
    if (_current(operation, turn)) _notify();
  }

  Future<void> submitText(String question) async {
    final turn = _turn;
    if (turn == null || !turn.ready || turn.mode != HelpMode.question) return;
    question = question.trim();
    if (question.isEmpty || question.runes.length > 1000) {
      final stop = _stop();
      turn
        ..phase = HelpPhase.entry
        ..allowResume = false
        ..notice = 'Enter a question between 1 and 1,000 characters.';
      _notify();
      await stop;
      return;
    }
    turn
      ..question = question
      ..clarification = null;
    await _submit(turn);
  }

  Future<void> retry() async {
    final turn = _turn;
    if (turn == null) return;
    if (!turn.ready) {
      await _start(
        turn.mode,
        typed: turn.mode == HelpMode.question,
        question: turn.question,
      );
    } else if (turn.mode == HelpMode.question && turn.question.isEmpty) {
      await useText();
    } else {
      await _submit(turn);
    }
  }

  Future<void> clarify(String label) async {
    final turn = _turn;
    if (turn == null ||
        turn.resumed ||
        playback.isPlaying ||
        turn.clarification != null ||
        turn.result?.options.contains(label) != true)
      return;
    turn.clarification = label;
    await _submit(turn);
  }

  Future<void> _submit(HelpTurn turn) async {
    final stop = _stop();
    final operation = _operation;
    turn
      ..phase = HelpPhase.waiting
      ..notice = null
      ..result = null
      ..saved = false;
    _notify();
    await stop;
    if (!_current(operation, turn)) return;

    final book = playback.book;
    final request = (
      requestId: _identity(),
      bookId: book.key.bookId,
      packageVersion: book.key.version,
      manifestFingerprint: book.fingerprint,
      cutoffMs: turn.cutoffMs,
    );
    final attempt = (playerSessionId: playback.id, request: request);
    _active = attempt;
    try {
      final call = _transport.submit(
        HelpInput(
          request,
          turn.mode,
          question: turn.mode == HelpMode.question ? turn.question : null,
          clarification: turn.clarification,
        ),
      );
      _call = call;
      final raw = await call.result;
      if (!_current(operation, turn)) return;
      _call = null;
      if (!acceptsHelpResponse(
        active: _active,
        started: attempt,
        echoed: echoedIdentity(raw),
      )) {
        throw const HelpException(
          'The answer did not match this listening position. Try again.',
        );
      }
      final result = checkedResult(raw, book, turn.cutoffMs);
      if (result.outcome == HelpOutcome.clarification &&
          (turn.clarification != null || turn.mode != HelpMode.question)) {
        throw const HelpException('Story help could not resolve the question.');
      }
      turn.result = result;
      if (result.outcome == HelpOutcome.clarification) {
        turn.phase = HelpPhase.result;
        _notify();
        return;
      }

      turn.phase = HelpPhase.speaking;
      _notify();
      var spoken = false;
      try {
        spoken = await _speech.speak(
          playback.id,
          request.requestId,
          result.text,
        );
      } on Exception {
        // The checked result is still available as text.
      }
      if (!_current(operation, turn)) return;
      turn.phase = HelpPhase.result;
      _notify();
      if (spoken && turn.resume && turn.allowResume) {
        bool allowed() => _current(operation, turn) && turn.allowResume;
        if (_rewind()) {
          await playback.seek(
            turn.anchorMs - 5000,
            automatic: true,
            allowed: allowed,
          );
        }
        if (!allowed()) return;
        await playback.play(automatic: true, allowed: allowed);
        if (allowed()) turn.resumed = true;
      } else {
        turn.allowResume = false;
        await _speech.cancel();
      }
    } on HelpException catch (error) {
      if (_current(operation, turn)) _failed(turn, error.message);
    } catch (_) {
      if (_current(operation, turn) && turn.result == null) {
        _failed(turn, 'Story help could not be completed. Try again.');
      } else if (_current(operation, turn)) {
        turn.allowResume = false;
        await _stop(keepFocus: false);
      }
    }
  }

  void _failed(HelpTurn turn, String notice) {
    turn
      ..phase = HelpPhase.failed
      ..notice = notice;
    _notify();
  }

  Future<void> cancel() async {
    final stop = _stop(keepFocus: false);
    _turn = null;
    _notify();
    await stop;
  }

  Future<void> play() async {
    final turn = _turn;
    final operation = _operation + 1;
    if (turn?.phase == HelpPhase.result &&
        turn?.result?.outcome != HelpOutcome.clarification) {
      turn!.allowResume = false;
      await _stop(keepFocus: false);
      if (_operation == operation) turn.resumed = true;
    } else {
      await cancel();
    }
    if (!_closed && _operation == operation) {
      await playback.play(allowed: () => !_closed && _operation == operation);
    }
  }

  Future<void> seek(int positionMs) {
    if (_closed) return Future.value();
    return playback.seek(positionMs, before: cancel());
  }

  void _onPlayback(PlaybackCause cause) {
    switch (cause) {
      case PlaybackCause.seek:
        if (_turn != null && _turn!.phase != HelpPhase.opening) {
          unawaited(cancel());
        }
      case PlaybackCause.failed:
        if (_turn != null) unawaited(cancel());
      case PlaybackCause.interrupted:
        if (_turn?.phase != HelpPhase.result) {
          if (_turn != null) unawaited(cancel());
        } else {
          _turn!.allowResume = false;
          unawaited(_stop(keepFocus: false));
        }
      case PlaybackCause.started:
        final turn = _turn;
        if (turn != null &&
            turn.phase != HelpPhase.opening &&
            playback.isPlaying) {
          if (working ||
              turn.phase == HelpPhase.entry ||
              turn.result?.outcome == HelpOutcome.clarification) {
            unawaited(cancel());
          } else {
            turn.resumed = true;
          }
        }
      default:
        break;
    }
    _notify();
  }

  Future<void> background() async {
    final turn = _turn;
    if (turn != null && turn.phase != HelpPhase.result) {
      await cancel();
    } else if (turn != null) {
      turn.allowResume = false;
      await _stop(keepFocus: false);
    }
    playback.save();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await cancel();
    await _playbackEvents.cancel();
    await _changes.close();
  }
}
