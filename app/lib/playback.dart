import 'dart:async';

import 'library.dart';
import 'local_data.dart';
import 'played_history.dart';

enum PlaybackCause {
  opened,
  tick,
  started,
  paused,
  buffered,
  seek,
  autoSeek,
  interrupted,
  ended,
  closed,
  failed,
}

final class PlaybackReport {
  const PlaybackReport({
    required this.sessionId,
    required this.sequence,
    required this.positionMs,
    required this.playing,
    required this.cause,
    required this.ranges,
    this.wasPlaying = false,
  });

  final String sessionId;
  final int sequence;
  final int positionMs;
  final bool playing;
  final PlaybackCause cause;
  final List<PlayedRange> ranges;
  final bool wasPlaying;
}

abstract interface class Narration {
  Stream<PlaybackReport> get events;

  Future<PlaybackReport> open(Book book, String sessionId, int positionMs);

  Future<PlaybackReport> play(String sessionId, {bool automatic = false});

  Future<PlaybackReport> pause(String sessionId, {bool forHelp = false});

  Future<PlaybackReport> seek(
    String sessionId,
    int positionMs, {
    bool automatic = false,
  });

  Future<PlaybackReport> close(String sessionId);
}

enum WakeStatus { idle, starting, listening, detected, unavailable }

typedef WakeEvent = ({String sessionId, WakeStatus status, int? run});

abstract interface class WakePhrase {
  Stream<WakeEvent> get wakeEvents;

  Future<void> requestWakePermission();

  Future<void> configureWake(
    String sessionId, {
    required bool enabled,
    required bool visible,
  });

  Future<PlaybackReport?> pauseForWake(String sessionId, int run);
}

final class PlaybackSession {
  PlaybackSession({
    required this.book,
    required this.id,
    required Narration narration,
    required ProgressRepository progress,
    DateTime Function()? now,
  }) : _narration = narration,
       _progress = progress,
       _now = now ?? DateTime.now {
    final snapshot = _progress.read(book.key);
    positionMs = snapshot?.positionMs.clamp(0, book.durationMs) ?? 0;
    _revision = snapshot?.revision ?? 0;
    _history = PlayedHistory(
      durationMs: book.durationMs,
      ranges: snapshot?.ranges ?? [],
    );
    _events = _narration.events.listen(_accept);
  }

  final Book book;
  final String id;
  final Narration _narration;
  final ProgressRepository _progress;
  final DateTime Function() _now;
  final _changes = StreamController<PlaybackCause>.broadcast(sync: true);
  late final PlayedHistory _history;
  late final StreamSubscription<PlaybackReport> _events;
  Future<void> _commands = Future.value();
  var _sequence = -1;
  late int _revision;
  DateTime? _lastSave;
  var _closing = false;
  var _closed = false;
  var isPlaying = false;
  var ended = false;
  var saveFailed = false;
  late int positionMs;

  Stream<PlaybackCause> get changes => _changes.stream;

  Future<void> open() => _enqueue(() async {
    _accept(await _narration.open(book, id, positionMs));
  });

  Future<void> play({bool automatic = false, bool Function()? allowed}) =>
      _enqueue(() async {
        if (allowed?.call() == false) return;
        _accept(await _narration.play(id, automatic: automatic));
      });

  Future<bool?> pause({bool forHelp = false, int? wakeRun}) =>
      _enqueue(() async {
        final narration = _narration;
        final report = wakeRun == null
            ? await narration.pause(id, forHelp: forHelp)
            : await (narration as WakePhrase).pauseForWake(id, wakeRun);
        if (report == null) return null;
        _accept(report);
        return report.wasPlaying;
      });

  Future<void> seek(
    int position, {
    bool automatic = false,
    bool Function()? allowed,
    Future<void>? before,
  }) => _enqueue(() async {
    await before;
    if (allowed?.call() == false) return;
    _accept(
      await _narration.seek(
        id,
        position.clamp(0, book.durationMs),
        automatic: automatic,
      ),
    );
  });

  Future<void> close() {
    if (_closing) return _commands;
    _closing = true;
    return _enqueue(() async {
      try {
        _accept(await _narration.close(id));
      } finally {
        _closed = true;
        save();
        await _events.cancel();
        await _changes.close();
      }
    }, allowClosing: true);
  }

  Future<T> _enqueue<T>(
    Future<T> Function() operation, {
    bool allowClosing = false,
  }) {
    if (_closed || (_closing && !allowClosing)) {
      return Future.error(StateError('Playback session ended'));
    }
    final result = _commands.then((_) => operation());
    _commands = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  void _accept(PlaybackReport report) {
    if (_closed ||
        (_closing && report.cause != PlaybackCause.closed) ||
        report.sessionId != id ||
        report.sequence <= _sequence) {
      return;
    }
    _sequence = report.sequence;
    for (final range in report.ranges) {
      _history.record(
        range.startMs.clamp(0, book.durationMs),
        range.endMs.clamp(0, book.durationMs),
      );
    }
    positionMs = report.positionMs.clamp(0, book.durationMs);
    isPlaying = report.playing;
    if (report.cause == PlaybackCause.ended) {
      ended = true;
    } else if (report.cause == PlaybackCause.seek ||
        report.cause == PlaybackCause.autoSeek ||
        report.cause == PlaybackCause.opened) {
      ended = false;
    }
    switch (report.cause) {
      case PlaybackCause.paused:
      case PlaybackCause.seek:
      case PlaybackCause.autoSeek:
      case PlaybackCause.buffered:
      case PlaybackCause.interrupted:
      case PlaybackCause.ended:
      case PlaybackCause.failed:
        save();
      case PlaybackCause.tick:
        final lastSave = _lastSave;
        if (isPlaying &&
            (lastSave == null ||
                _now().difference(lastSave) >= const Duration(seconds: 5))) {
          save();
        }
      case PlaybackCause.opened:
      case PlaybackCause.started:
      case PlaybackCause.closed:
        break;
    }
    _changes.add(report.cause);
  }

  void save() {
    final savedAt = _now();
    _lastSave = savedAt;
    saveFailed = !_progress.save(
      book.key,
      ProgressSnapshot(
        positionMs: positionMs,
        ranges: _history.ranges,
        revision: ++_revision,
        updatedAt: savedAt.millisecondsSinceEpoch,
      ),
    );
    if (!_closed) _progress.retryOtherBooks(book.key);
  }
}
