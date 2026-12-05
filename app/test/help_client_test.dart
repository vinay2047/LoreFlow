import 'package:flutter_test/flutter_test.dart';
import 'package:loreflow/help_client.dart';

void main() {
  test('demo help targets the laptop loopback alias from the emulator', () {
    final transport = DeviceHelpTransport.forDemo(debugBuild: true);

    expect(transport.endpoint, Uri.parse('http://10.0.2.2:8000/v1/help'));
  });

  test('non-debug builds have no demo help endpoint', () {
    final transport = DeviceHelpTransport.forDemo(debugBuild: false);

    expect(transport.endpoint, isNull);
  });

  test('HelpInput includes response_language when specified', () {
    const identity = (
      requestId: 'r1',
      bookId: 'b1',
      packageVersion: 'v1',
      manifestFingerprint: 'fp1',
      cutoffMs: 1000,
    );
    final payload = const HelpInput(
      identity,
      HelpMode.question,
      question: 'Who is Peterson?',
      responseLanguage: 'hi',
    ).toJson();
    expect(payload['response_language'], 'hi');
  });
}
