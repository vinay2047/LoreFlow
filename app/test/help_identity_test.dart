import 'package:loreflow/help_identity.dart';
import 'package:test/test.dart';

void main() {
  const request = (
    requestId: 'first',
    bookId: 'a',
    packageVersion: '1',
    manifestFingerprint: 'manifest-a',
    cutoffMs: 1500,
  );
  const started = (playerSessionId: 'session-a', request: request);

  test('U-P04 accepts the active attempt with all echoed fields matching', () {
    expect(
      acceptsHelpResponse(active: started, started: started, echoed: request),
      isTrue,
    );
  });

  test('U-P04 ignores responses after cancellation or reopening the title', () {
    for (final active in [
      null,
      (playerSessionId: 'reopened', request: request),
    ]) {
      expect(
        acceptsHelpResponse(active: active, started: started, echoed: request),
        isFalse,
      );
    }
  });

  test('U-P04 ignores an old response after retry at the same cutoff', () {
    const retry = (
      requestId: 'retry',
      bookId: 'a',
      packageVersion: '1',
      manifestFingerprint: 'manifest-a',
      cutoffMs: 1500,
    );
    expect(
      acceptsHelpResponse(
        active: (playerSessionId: started.playerSessionId, request: retry),
        started: started,
        echoed: request,
      ),
      isFalse,
    );
  });

  test('U-P04 rejects each mismatched response field', () {
    final alternatives = [
      ('second', 'a', '1', 'manifest-a', 1500),
      ('first', 'b', '1', 'manifest-a', 1500),
      ('first', 'a', '2', 'manifest-a', 1500),
      ('first', 'a', '1', 'wrong', 1500),
      ('first', 'a', '1', 'manifest-a', 1501),
    ];
    for (final (id, book, version, fingerprint, cutoff) in alternatives) {
      expect(
        acceptsHelpResponse(
          active: started,
          started: started,
          echoed: (
            requestId: id,
            bookId: book,
            packageVersion: version,
            manifestFingerprint: fingerprint,
            cutoffMs: cutoff,
          ),
        ),
        isFalse,
      );
    }
  });
}
