import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'help_client.dart' show demoServiceHost;
import 'help_session.dart';
import 'library.dart';
import 'playback.dart';
import 'played_history.dart';

final class AndroidDevice implements Narration, PhoneSpeech, WakePhrase {
  AndroidDevice({Uri? kokoroEndpoint, this.hostResolver})
    : _kokoroEndpoint = kokoroEndpoint;

  static const _device = MethodChannel('io.loreflow/device');
  static const _playback = EventChannel('io.loreflow/device/playback');
  static const _voice = EventChannel('io.loreflow/device/voice');
  static const _maxSpeechBytes = 1500000;
  static const _kokoroAudioTimeout = Duration(seconds: 5);

  final Uri? _kokoroEndpoint;
  String Function()? hostResolver;
  HttpClient? _pendingVoice;

  Uri? get _resolvedKokoroEndpoint {
    if (_kokoroEndpoint != null) return _kokoroEndpoint;
    final custom = hostResolver?.call().trim() ?? '';
    if (custom.isNotEmpty) return Uri.http('$custom:8002', '/v1/speech');
    return kDebugMode ? Uri.http('$demoServiceHost:8002', '/v1/speech') : null;
  }

  @override
  late final Stream<PlaybackReport> events = _playback
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .map((event) => _decode(event as Map));

  late final Stream<Map> _voiceEvents = _voice
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .cast<Map>();

  @override
  late final Stream<WakeEvent> wakeEvents = _voiceEvents
      .where((event) => event['status'] != 'captureReady')
      .map(
        (event) => (
          sessionId: event['sessionId'] as String,
          status: WakeStatus.values.byName(event['status'] as String),
          run: event['run'] as int?,
        ),
      );

  @override
  Future<void> requestWakePermission() =>
      _device.invokeMethod<void>('requestWakePermission');

  @override
  Future<void> configureWake(
    String sessionId, {
    required bool enabled,
    required bool visible,
  }) => _device.invokeMethod<void>('configureWake', {
    'sessionId': sessionId,
    'enabled': enabled,
    'visible': visible,
  });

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
  Future<PlaybackReport?> pauseForWake(String sessionId, int run) async {
    final report = await _device.invokeMapMethod('pause', {
      'sessionId': sessionId,
      'forHelp': true,
      'wakeRun': run,
    });
    return report == null ? null : _decode(report);
  }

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
  Future<String?> capture(
    String playerSession, {
    required void Function() onReady,
  }) async {
    final id = newIdentity();
    final readiness = _voiceEvents.listen((event) {
      if (event['status'] == 'captureReady' &&
          event['sessionId'] == playerSession &&
          event['captureId'] == id) {
        onReady();
      }
    }, onError: (Object _) {});
    try {
      return await _device.invokeMethod<String>('capture', {
        'sessionId': playerSession,
        'captureId': id,
      });
    } finally {
      await readiness.cancel();
    }
  }

  @override
  Future<void> stopCapture() => _device.invokeMethod<void>('stopCapture');

  @override
  Future<bool> speak(
    String playerSession,
    String utteranceId,
    String text, {
    String language = 'en',
  }) async {
    Uint8List? audio;
    final endpoint = _resolvedKokoroEndpoint;
    if (language == 'en' && endpoint != null) {
      _pendingVoice?.close(force: true);
      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 350)
        ..findProxy = (_) => 'DIRECT';
      _pendingVoice = client;
      try {
        audio = await _readVoice(
          client,
          endpoint,
          text,
        ).timeout(_kokoroAudioTimeout);
      } on IOException {
        // Android's local voice remains available when Kokoro is unreachable.
      } on TimeoutException {
        // Fall back rather than leaving narration paused indefinitely.
      } finally {
        client.close(force: true);
      }
      if (!identical(_pendingVoice, client)) return false;
      _pendingVoice = null;
    }
    return await _device.invokeMethod<bool>('speak', {
          'sessionId': playerSession,
          'utteranceId': utteranceId,
          'text': text,
          if (language != 'en') 'language': language,
          if (audio != null) 'waveform': audio,
        }) ??
        false;
  }

  Future<Uint8List?> _readVoice(
    HttpClient client,
    Uri endpoint,
    String text,
  ) async {
    final body = utf8.encode(jsonEncode({'text': text}));
    final request = await client.postUrl(endpoint);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.contentLength = body.length;
    request.add(body);
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok ||
        response.headers.contentType?.mimeType != 'audio/wav' ||
        response.contentLength < 44 ||
        response.contentLength > _maxSpeechBytes) {
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > response.contentLength) return null;
      bytes.add(chunk);
    }
    return bytes.length == response.contentLength ? bytes.takeBytes() : null;
  }

  @override
  Future<void> cancel({bool keepFocus = false}) {
    final client = _pendingVoice;
    _pendingVoice = null;
    client?.close(force: true);
    return _device.invokeMethod<void>('cancelSpeech', {'keepFocus': keepFocus});
  }
}
