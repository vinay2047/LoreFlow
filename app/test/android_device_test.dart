import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loreflow/android_device.dart';

final class RealHttpOverrides extends HttpOverrides {}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('io.loreflow/device');
  late List<MethodCall> calls;
  late HttpServer server;
  late AndroidDevice device;

  Future<bool> speak(String text) => HttpOverrides.runWithHttpOverrides(
    () => device.speak('book-session', 'answer', text),
    RealHttpOverrides(),
  );

  setUp(() async {
    calls = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return Future.value(call.method == 'speak' ? true : null);
    });
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    device = AndroidDevice(
      kokoroEndpoint: Uri.http('127.0.0.1:${server.port}', '/v1/speech'),
    );
  });

  tearDown(() async {
    await server.close(force: true);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'passes the verified text and Kokoro audio to the native player',
    () async {
      const text = 'The narrator visited Sherlock Holmes.';
      final audio = Uint8List.fromList(List<int>.generate(48, (i) => i));
      server.listen((request) async {
        expect(request.uri.path, '/v1/speech');
        expect(
          request.contentLength,
          utf8.encode(jsonEncode({'text': text})).length,
        );
        expect(jsonDecode(await utf8.decoder.bind(request).join()), {
          'text': text,
        });
        request.response.headers.contentType = ContentType('audio', 'wav');
        request.response.contentLength = audio.length;
        request.response.add(audio);
        await request.response.close();
      });

      expect(await speak(text), isTrue);
      expect(calls.single.method, 'speak');
      expect(calls.single.arguments, {
        'sessionId': 'book-session',
        'utteranceId': 'answer',
        'text': text,
        'waveform': audio,
      });
    },
  );

  test('waits up to five seconds for a slow Kokoro response', () async {
    const text = 'A three-sentence recap that is still being synthesized.';
    final audio = Uint8List.fromList(List<int>.generate(48, (i) => i));
    server.listen((request) async {
      await request.drain<void>();
      await Future<void>.delayed(const Duration(seconds: 3));
      request.response.headers.contentType = ContentType('audio', 'wav');
      request.response.contentLength = audio.length;
      request.response.add(audio);
      await request.response.close();
    });

    expect(await speak(text), isTrue);
    expect(calls.single.method, 'speak');
    expect(calls.single.arguments, {
      'sessionId': 'book-session',
      'utteranceId': 'answer',
      'text': text,
      'waveform': audio,
    });
  });

  test('uses Android speech when the local worker is unavailable', () async {
    server.listen((request) async {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
    });

    expect(await speak('A checked answer.'), isTrue);
    expect(calls.single.method, 'speak');
    expect(calls.single.arguments, {
      'sessionId': 'book-session',
      'utteranceId': 'answer',
      'text': 'A checked answer.',
    });
  });

  test('cancelling synthesis prevents stale speech and fallback', () async {
    final arrived = Completer<void>();
    server.listen((request) async {
      await request.drain<void>();
      arrived.complete();
    });

    final speech = speak('A checked answer.');
    await arrived.future.timeout(const Duration(seconds: 3));
    await device.cancel();

    expect(await speech, isFalse);
    expect(calls.map((call) => call.method), ['cancelSpeech']);
  });
}
