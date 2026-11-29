import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

import 'android_device.dart';
import 'help_client.dart';
import 'help_session.dart';
import 'library.dart';
import 'local_data.dart';
import 'notebook_view.dart';
import 'playback.dart';
import 'time_labels.dart';

const ink = Color(0xff172433);
const paper = Color(0xfff8f4ed);
const slate = Color(0xff4d5c64);
const copper = Color(0xff965035);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LoreFlow());
}

ThemeData _theme() {
  final color = ColorScheme.fromSeed(
    seedColor: copper,
    brightness: Brightness.light,
    surface: paper,
  );
  return ThemeData(
    colorScheme: color.copyWith(primary: copper, onSurface: ink),
    scaffoldBackgroundColor: paper,
    appBarTheme: const AppBarTheme(
      backgroundColor: paper,
      foregroundColor: ink,
    ),
    useMaterial3: true,
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
    ),
  );
}

typedef _AppState = ({
  List<Book> books,
  LocalData localData,
  ProgressRepository progress,
});

class LoreFlow extends StatefulWidget {
  const LoreFlow({super.key});

  @override
  State<LoreFlow> createState() => _LoreFlowState();
}

class _LoreFlowState extends State<LoreFlow> {
  final _device = AndroidDevice();
  late final Future<_AppState> _initial = _load();

  Future<_AppState> _load() async {
    final books = await loadLibrary(rootBundle.loadString);
    final data = LocalData(sqlite3.open(await _device.databasePath()));
    return (books: books, localData: data, progress: ProgressRepository(data));
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'LoreFlow',
    debugShowCheckedModeBanner: false,
    theme: _theme(),
    home: FutureBuilder<_AppState>(
      future: _initial,
      builder: (context, snapshot) {
        final state = snapshot.data;
        if (state != null) {
          return LibraryView(
            books: state.books,
            data: state.localData,
            progress: state.progress,
            narration: _device,
            speech: _device,
            transport: DeviceHelpTransport.forDemo(debugBuild: kDebugMode),
          );
        }
        return Scaffold(
          appBar: AppBar(title: const Text('LoreFlow')),
          body: Center(
            child: snapshot.hasError
                ? const Text('The bundled library could not be opened.')
                : const CircularProgressIndicator.adaptive(),
          ),
        );
      },
    ),
  );
}

class LibraryView extends StatefulWidget {
  const LibraryView({
    super.key,
    required this.books,
    required this.data,
    required this.progress,
    required this.narration,
    required this.speech,
    required this.transport,
  });

  final List<Book> books;
  final LocalData data;
  final ProgressRepository progress;
  final Narration narration;
  final PhoneSpeech speech;
  final HelpTransport transport;

  @override
  State<LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends State<LibraryView> {
  var _opening = false;

  Future<void> _open(Book book) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => PlayerView(
            book: book,
            data: widget.data,
            progress: widget.progress,
            narration: widget.narration,
            speech: widget.speech,
            transport: widget.transport,
          ),
        ),
      );
      widget.progress.retry(book.key);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _settings() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: SwitchListTile(
              title: const Text('Rewind after spoken help'),
              subtitle: const Text('Resume narration five seconds earlier.'),
              value: widget.data.rewindEnabled,
              onChanged: (value) {
                try {
                  widget.data.setRewindEnabled(value);
                  refresh(() {});
                } on Exception {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('The setting could not be saved.'),
                    ),
                  );
                }
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text(
        'LoreFlow',
        style: TextStyle(fontWeight: FontWeight.w800),
      ),
      actions: [
        IconButton(
          tooltip: 'Listening settings',
          onPressed: _settings,
          icon: const Icon(Icons.tune_rounded),
        ),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 36, 20, 28),
            children: [
              Text('Your library', style: _serif(context, 42)),
              const SizedBox(height: 28),
              if (widget.books.isEmpty)
                const Text('This build has no bundled audiobooks.'),
              for (final book in widget.books) ...[
                _LibraryTile(
                  book: book,
                  position: widget.progress.read(book.key)?.positionMs,
                  onTap: _opening ? null : () => _open(book),
                ),
                const SizedBox(height: 14),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

TextStyle _serif(BuildContext context, double size) => Theme.of(context)
    .textTheme
    .headlineMedium!
    .copyWith(fontFamily: 'serif', fontSize: size, height: 1.12, color: ink);

class _LibraryTile extends StatelessWidget {
  const _LibraryTile({
    required this.book,
    required this.position,
    required this.onTap,
  });

  final Book book;
  final int? position;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xfffffcf6),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: const BorderSide(color: Color(0xffe0d9cc)),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            _BookMark(title: book.title, size: 72),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.title, style: _serif(context, 22)),
                  const SizedBox(height: 5),
                  Text('${book.author} · ${durationLabel(book.durationMs)}'),
                  const SizedBox(height: 10),
                  Text(
                    position == null
                        ? 'Start listening'
                        : 'Resume at ${timeLabel(position!)}',
                    style: const TextStyle(
                      color: copper,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: slate),
          ],
        ),
      ),
    ),
  );
}

class _BookMark extends StatelessWidget {
  const _BookMark({required this.title, required this.size});

  final String title;
  final double size;

  @override
  Widget build(BuildContext context) {
    final palette = [
      const Color(0xff263b4a),
      const Color(0xff684c52),
      const Color(0xff465642),
    ];
    final color =
        palette[title.codeUnits.fold(0, (total, next) => total + next) %
            palette.length];
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size * 1.14,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(9),
        ),
        padding: EdgeInsets.all(size * 0.1),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xffc5ac7d)),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Icon(
            Icons.auto_stories_outlined,
            color: const Color(0xfff0dbb6),
            size: size * 0.4,
          ),
        ),
      ),
    );
  }
}

class PlayerView extends StatefulWidget {
  const PlayerView({
    super.key,
    required this.book,
    required this.data,
    required this.progress,
    required this.narration,
    required this.speech,
    required this.transport,
  });

  final Book book;
  final LocalData data;
  final ProgressRepository progress;
  final Narration narration;
  final PhoneSpeech speech;
  final HelpTransport transport;

  @override
  State<PlayerView> createState() => _PlayerViewState();
}

class _PlayerViewState extends State<PlayerView> with WidgetsBindingObserver {
  late final PlaybackSession _playback;
  late final HelpSession _help;
  late final StreamSubscription<PlaybackCause> _playbackEvents;
  late final StreamSubscription<void> _helpEvents;
  var _ready = false;
  var _closing = false;
  var _mayPop = false;
  var _failed = false;
  double? _scrub;

  @override
  void initState() {
    super.initState();
    _playback = PlaybackSession(
      book: widget.book,
      id: newIdentity(),
      narration: widget.narration,
      progress: widget.progress,
    );
    _help = HelpSession(
      playback: _playback,
      speech: widget.speech,
      transport: widget.transport,
      rewind: () => widget.data.rewindEnabled,
    );
    WidgetsBinding.instance.addObserver(this);
    _playbackEvents = _playback.changes.listen((cause) {
      if (cause == PlaybackCause.failed) _failed = true;
      if (mounted) setState(() {});
    });
    _helpEvents = _help.changes.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await _playback.open();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _exit() async {
    if (_closing) return;
    setState(() => _closing = true);
    try {
      await _help.close();
      await _playback.close();
    } catch (_) {
      // Playback close still commits the last confirmed snapshot.
    }
    if (!mounted) return;
    if (_playback.saveFailed)
      _message('Recent progress could not be saved. LoreFlow will retry.');
    setState(() => _mayPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Future<void> _action(Future<void> Function() operation) async {
    try {
      await operation();
    } catch (_) {
      if (mounted && !_closing)
        _message('The audio player could not finish this action.');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_closing &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      unawaited(_help.background());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_playbackEvents.cancel());
    unawaited(_helpEvents.cancel());
    if (!_closing) {
      unawaited(_help.close());
      unawaited(_playback.close().catchError((Object _) {}));
    }
    super.dispose();
  }

  void _message(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  Future<void> _recap() async {
    final mode = await showModalBottomSheet<HelpMode>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.history_rounded),
              title: const Text('Last minute'),
              onTap: () => Navigator.pop(context, HelpMode.recent),
            ),
            ListTile(
              leading: const Icon(Icons.auto_stories_outlined),
              title: const Text('Story so far'),
              onTap: () => Navigator.pop(context, HelpMode.story),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (mode != null && mounted && !_closing) await _help.recap(mode);
  }

  void _saveHelp(HelpTurn turn) {
    if (turn.saved || !turn.ready || !identical(_help.turn, turn)) return;
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final result = turn.result;
    try {
      widget.data.saveNote(
        NotebookEntry(
          id: newIdentity(),
          book: widget.book.key,
          kind: turn.mode.noteKind,
          chapterLabel: widget.book.chapterAt(turn.anchorMs).label,
          anchorMs: turn.anchorMs,
          cutoffMs: turn.cutoffMs,
          createdAt: timestamp,
          editedAt: timestamp,
          userText: turn.question.isEmpty ? null : turn.question,
          answer: result?.outcome == HelpOutcome.answer ? result?.text : null,
          sources: result?.sources ?? const [],
        ),
      );
      setState(() {
        turn.saved = true;
        turn.notice = null;
      });
    } on Exception {
      setState(() => turn.notice = 'The item could not be saved. Try again.');
    }
  }

  void _openNotebook() {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) =>
            NotebookView(data: widget.data, playback: _playback),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final position = _playback.positionMs;
    final ready = _ready && !_closing && !_failed;
    final turn = _help.turn;
    return PopScope<void>(
      canPop: _mayPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(_exit());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back to library',
            onPressed: _closing ? null : _exit,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          title: const Text('Now listening'),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 32),
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      _BookMark(title: book.title, size: 82),
                      const SizedBox(width: 18),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(book.title, style: _serif(context, 28)),
                            const SizedBox(height: 7),
                            Text(book.author),
                            const SizedBox(height: 3),
                            Text(
                              'Read by ${book.narrator}',
                              style: const TextStyle(color: slate),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  if (_failed)
                    const Text(
                      'This recording could not be played. Open the title again from the library.',
                    )
                  else if (!_ready)
                    const LinearProgressIndicator(),
                  if (ready) ...[
                    Text(
                      book.chapterAt(position).label,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Slider(
                      label: timeLabel((_scrub ?? position.toDouble()).round()),
                      semanticFormatterCallback: (value) =>
                          'Seek to ${timeLabel(value.round())}',
                      value: _scrub ?? position.toDouble(),
                      max: book.durationMs.toDouble(),
                      onChanged: (value) => setState(() => _scrub = value),
                      onChangeEnd: (value) async {
                        await _action(() => _help.seek(value.round()));
                        if (mounted) setState(() => _scrub = null);
                      },
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(timeLabel(position)),
                        Text(timeLabel(book.durationMs)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: 'Back 10 seconds',
                          onPressed: () =>
                              _action(() => _help.seek(position - 10000)),
                          icon: const Icon(Icons.replay_10_rounded),
                          iconSize: 30,
                        ),
                        const SizedBox(width: 18),
                        IconButton.filled(
                          tooltip: _playback.isPlaying ? 'Pause' : 'Play',
                          iconSize: 36,
                          padding: const EdgeInsets.all(16),
                          onPressed: () => _action(() async {
                            if (_playback.isPlaying) {
                              await _playback.pause();
                            } else if ((_playback.ended ||
                                    position >= book.durationMs) &&
                                !_help.working) {
                              await _help.seek(0);
                              await _help.play();
                            } else {
                              await _help.play();
                            }
                          }),
                          icon: Icon(
                            _playback.isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                        const SizedBox(width: 66),
                      ],
                    ),
                    const SizedBox(height: 20),
                    if (_playback.hasSkippedAudio)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Story help covers 0:00 to '
                              '${timeLabel(_playback.cutoffMs)}. '
                              'Play the skipped audio to include more.',
                            ),
                            TextButton(
                              onPressed: () =>
                                  _action(() => _help.seek(_playback.cutoffMs)),
                              child: const Text('Go to skipped audio'),
                            ),
                          ],
                        ),
                      ),
                    if (_playback.saveFailed)
                      const Text(
                        'Recent progress could not be saved. LoreFlow will retry.',
                      ),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: () => _help.ask(),
                          icon: const Icon(Icons.mic_none_rounded),
                          label: const Text('Ask'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _recap,
                          icon: const Icon(Icons.subject_rounded),
                          label: const Text('Recap'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _openNotebook,
                          icon: const Icon(Icons.bookmark_border_rounded),
                          label: const Text('Notebook'),
                        ),
                      ],
                    ),
                    if (turn != null) ...[
                      const SizedBox(height: 20),
                      _HelpPanel(
                        key: ObjectKey(turn),
                        turn: turn,
                        help: _help,
                        onSave: () => _saveHelp(turn),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HelpPanel extends StatefulWidget {
  const _HelpPanel({
    super.key,
    required this.turn,
    required this.help,
    required this.onSave,
  });

  final HelpTurn turn;
  final HelpSession help;
  final VoidCallback onSave;

  @override
  State<_HelpPanel> createState() => _HelpPanelState();
}

class _HelpPanelState extends State<_HelpPanel> {
  late final TextEditingController _question = TextEditingController(
    text: widget.turn.question,
  );
  String _lastQuestion = '';

  @override
  void initState() {
    super.initState();
    _lastQuestion = widget.turn.question;
  }

  @override
  void didUpdateWidget(_HelpPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_lastQuestion != widget.turn.question) {
      _lastQuestion = widget.turn.question;
      _question.text = _lastQuestion;
    }
  }

  @override
  void dispose() {
    _question.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final turn = widget.turn;
    final help = widget.help;
    final result = turn.result;
    final recapTitle = switch (turn.mode) {
      HelpMode.recent => 'Last minute',
      HelpMode.story => 'Story so far',
      HelpMode.question => null,
    };
    return Card(
      color: const Color(0xfffffcf6),
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (turn.phase != HelpPhase.entry && turn.question.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  turn.question,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            if (turn.notice case final notice?)
              Semantics(liveRegion: true, child: Text(notice)),
            switch (turn.phase) {
              HelpPhase.opening => const Text('Pausing narration…'),
              HelpPhase.capture => const Text('Listening…'),
              HelpPhase.waiting => const Text('Finding an answer…'),
              HelpPhase.speaking ||
              HelpPhase.result when result != null => Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (recapTitle != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '$recapTitle · through ${timeLabel(turn.cutoffMs)}',
                          style: const TextStyle(color: slate),
                        ),
                      ),
                    Text(
                      result.text,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    for (final source in result.sources)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '${source.chapterLabel} · ${timeLabel(source.startMs)}',
                          style: const TextStyle(color: slate),
                        ),
                      ),
                    if (result.options.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final label in result.options)
                            ActionChip(
                              label: Text(label),
                              onPressed: () => help.clarify(label),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
              HelpPhase.entry => Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 6),
                child: TextField(
                  controller: _question,
                  decoration: const InputDecoration(labelText: 'Your question'),
                  textInputAction: TextInputAction.send,
                  onSubmitted: help.submitText,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: 1000,
                ),
              ),
              _ => const SizedBox.shrink(),
            },
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                if (turn.phase == HelpPhase.capture)
                  TextButton(
                    onPressed: help.stopCapture,
                    child: const Text('Stop'),
                  ),
                if (turn.phase == HelpPhase.capture)
                  TextButton(
                    onPressed: help.useText,
                    child: const Text('Type'),
                  ),
                if (turn.phase == HelpPhase.entry) ...[
                  FilledButton(
                    onPressed: () => help.submitText(_question.text),
                    child: const Text('Ask question'),
                  ),
                  TextButton(
                    onPressed: help.retryVoice,
                    child: const Text('Retry microphone'),
                  ),
                ],
                if (turn.phase == HelpPhase.failed)
                  TextButton(onPressed: help.retry, child: const Text('Retry')),
                if (turn.mode == HelpMode.question &&
                    turn.ready &&
                    (turn.phase == HelpPhase.waiting ||
                        turn.phase == HelpPhase.failed ||
                        turn.phase == HelpPhase.speaking ||
                        turn.phase == HelpPhase.result))
                  TextButton(
                    onPressed: help.useText,
                    child: const Text('Edit question'),
                  ),
                if (turn.ready &&
                    result?.outcome != HelpOutcome.clarification &&
                    (result != null ||
                        (turn.phase == HelpPhase.failed &&
                            turn.question.isNotEmpty)))
                  TextButton.icon(
                    onPressed: turn.saved ? null : widget.onSave,
                    icon: Icon(
                      turn.saved
                          ? Icons.bookmark_rounded
                          : Icons.bookmark_border_rounded,
                    ),
                    label: Text(turn.saved ? 'Saved' : 'Save'),
                  ),
                TextButton(
                  onPressed: help.cancel,
                  child: Text(
                    turn.phase == HelpPhase.result ? 'Dismiss' : 'Cancel',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
