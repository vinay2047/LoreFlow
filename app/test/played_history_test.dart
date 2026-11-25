import 'package:loreflow/played_history.dart';
import 'package:test/test.dart';

void main() {
  test('U-P01 seek before playing leaves cutoff at zero', () {
    final history = PlayedHistory(durationMs: 10000)..record(6000, 8000);
    expect(history.cutoffAt(8000), 0);
  });

  test(
    'U-P01 delayed first tick still counts when playback begins at zero',
    () {
      final history = PlayedHistory(durationMs: 10000)..record(0, 1200);
      expect(history.cutoffAt(1200), 1200);
    },
  );

  test('U-P01 pause, resume and overlapping playback merge ranges', () {
    final history = PlayedHistory(durationMs: 10000)
      ..record(0, 1200)
      ..record(1200, 3000)
      ..record(1000, 2200);
    expect(history.ranges, [(startMs: 0, endMs: 3000)]);
  });

  test('U-P02 skipping leaves a gap until all of it is replayed', () {
    final history = PlayedHistory(durationMs: 10000)
      ..record(0, 1500)
      ..record(5000, 7500)
      ..record(1501, 5000);
    expect(history.cutoffAt(7500), 1500);
    history.record(1500, 1501);
    expect(history.cutoffAt(7500), 7500);
    expect(history.ranges, [(startMs: 0, endMs: 7500)]);
  });

  test('U-P02 rewind lowers cutoff and preserves confirmed history', () {
    final history = PlayedHistory(durationMs: 10000)..record(0, 7500);
    expect(history.cutoffAt(2000), 2000);
    expect(history.cutoffAt(7500), 7500);
  });

  test('U-P03 restoring out-of-order ranges preserves the cutoff', () {
    final history = PlayedHistory(
      durationMs: 10000,
      ranges: [(startMs: 4000, endMs: 10000), (startMs: 0, endMs: 2000)],
    );
    expect(history.cutoffAt(10000), 2000);
    history.record(2000, 4000);
    expect(history.cutoffAt(10000), 10000);
  });

  test('U-P03 rejects invalid intervals without losing valid history', () {
    final history = PlayedHistory(durationMs: 10000)..record(0, 7500);
    expect(() => history.record(-1, 300), throwsRangeError);
    expect(() => history.record(5000, 4999), throwsRangeError);
    expect(() => history.record(7500, 10001), throwsRangeError);
    expect(() => history.cutoffAt(10001), throwsRangeError);
    history.record(10000, 10000);
    expect(history.ranges, [(startMs: 0, endMs: 7500)]);
  });
}
