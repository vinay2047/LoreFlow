String timeLabel(int milliseconds) {
  final seconds = milliseconds ~/ 1000;
  final minutes = seconds ~/ 60;
  return '$minutes:${(seconds % 60).toString().padLeft(2, '0')}';
}

String durationLabel(int milliseconds) =>
    '${(milliseconds / 60000).round()} min';
