import 'package:flutter/services.dart';

import 'help_session.dart';
import 'library.dart';
import 'playback.dart';
import 'played_history.dart';

final class AndroidDevice implements Narration, PhoneSpeech {
  static const _device = MethodChannel('io.loreflow/device');
  static const _playback = EventChannel('io.loreflow/device/playback');

  @override
  late final Stream<PlaybackReport> events = _playback
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .map((event) => _decode(event as Map));

  Future<String> databasePath() async =>
      (await _device.invokeMethod<String>('databasePath'))!;

  static PlaybackReport _decode(Map map) => PlaybackReport(
    sessionId: map['sessionId'] as String,
    sequence: map['sequence'] as int,
    positionMs: map['positionMs'] as int,
    playing: map['playing'] as bool,
    wasPlaying: map['wasPlaying'] as bool,
    cause: PlaybackCause.values.byName(map['cause'] as String),
    ranges: List<PlayedRange>.unmodifiable(
      (map['ranges'] as List).map((value) {
        final pair = value as List;
        return (startMs: pair[0] as int, endMs: pair[1] as int);
      }),
    ),
  );

  Future<PlaybackReport> _report(
    String method,
    String id, [
    Map<String, Object> args = const {},
  ]) async {
    final response = await _device.invokeMapMethod(method, {
      'sessionId': id,
      ...args,
    });
    if (response == null) throw StateError('The audio player did not respond');
    return _decode(response);
  }

  @override
  Future<PlaybackReport> open(Book book, String sessionId, int positionMs) =>
      _report('open', sessionId, {
        'audioAsset': book.audioAsset,
        'title': book.title,
        'author': book.author,
        'positionMs': positionMs,
      });

  @override
  Future<PlaybackReport> play(String sessionId, {bool automatic = false}) =>
      _report('play', sessionId, {'automatic': automatic});

  @override
  Future<PlaybackReport> pause(String sessionId, {bool forHelp = false}) =>
      _report('pause', sessionId, {'forHelp': forHelp});

  @override
  Future<PlaybackReport> seek(
    String sessionId,
    int positionMs, {
    bool automatic = false,
  }) => _report('seek', sessionId, {
    'positionMs': positionMs,
    'automatic': automatic,
  });

  @override
  Future<PlaybackReport> close(String sessionId) => _report('close', sessionId);

  @override
  Future<String?> capture(String playerSession) =>
      _device.invokeMethod<String>('capture', {'sessionId': playerSession});

  @override
  Future<void> stopCapture() => _device.invokeMethod<void>('stopCapture');

  @override
  Future<bool> speak(
    String playerSession,
    String utteranceId,
    String text,
  ) async =>
      await _device.invokeMethod<bool>('speak', {
        'sessionId': playerSession,
        'utteranceId': utteranceId,
        'text': text,
      }) ??
      false;

  @override
  Future<void> cancel({bool keepFocus = false}) =>
      _device.invokeMethod<void>('cancelSpeech', {'keepFocus': keepFocus});
}
