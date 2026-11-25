import 'dart:math';

typedef PlayedRange = ({int startMs, int endMs});

/// Confirmed playback intervals for one book and package version.
final class PlayedHistory {
  PlayedHistory({
    required this.durationMs,
    Iterable<PlayedRange> ranges = const [],
  }) {
    if (durationMs <= 0) {
      throw ArgumentError.value(durationMs, 'durationMs');
    }
    for (final range in ranges) {
      record(range.startMs, range.endMs);
    }
  }

  final int durationMs;
  List<PlayedRange> _ranges = [];

  List<PlayedRange> get ranges => List.unmodifiable(_ranges);

  int get contiguousEndMs => _ranges.isNotEmpty && _ranges.first.startMs == 0
      ? _ranges.first.endMs
      : 0;

  int cutoffAt(int positionMs) {
    RangeError.checkValueInInterval(positionMs, 0, durationMs, 'positionMs');
    return min(positionMs, contiguousEndMs);
  }

  /// Callers close an interval at the last confirmed position before a seek.
  void record(int startMs, int endMs) {
    RangeError.checkValueInInterval(startMs, 0, durationMs, 'startMs');
    RangeError.checkValueInInterval(endMs, startMs, durationMs, 'endMs');
    if (startMs == endMs) return;

    final sorted = [..._ranges, (startMs: startMs, endMs: endMs)]
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    final merged = <PlayedRange>[];
    for (final range in sorted) {
      if (merged.isEmpty || merged.last.endMs < range.startMs) {
        merged.add(range);
      } else {
        final previous = merged.removeLast();
        merged.add((
          startMs: previous.startMs,
          endMs: max(previous.endMs, range.endMs),
        ));
      }
    }
    _ranges = merged;
  }
}
