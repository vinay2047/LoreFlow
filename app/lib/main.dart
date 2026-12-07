import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

import 'android_device.dart';
import 'character_graph.dart';
import 'help_client.dart';
import 'help_session.dart';
import 'library.dart';
import 'local_data.dart';
import 'notebook_view.dart';
import 'playback.dart';
import 'time_labels.dart';
import 'listening_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LoreFlow());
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
  var _themeMode = ThemeMode.system;

  void _applyNightMode(bool enabled) {
    setState(() => _themeMode = enabled ? ThemeMode.dark : ThemeMode.light);
  }

  Future<_AppState> _load() async {
    final books = await loadLibrary(rootBundle.loadString);
    final data = LocalData(sqlite3.open(await _device.databasePath()));
    _device.hostResolver = () => data.serverHost;
    final nightMode = data.nightMode;
    if (mounted && nightMode != null) _applyNightMode(nightMode);
    return (books: books, localData: data, progress: ProgressRepository(data));
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'LoreFlow',
    debugShowCheckedModeBanner: false,
    theme: listeningTheme(Brightness.light),
    darkTheme: listeningTheme(Brightness.dark),
    themeMode: _themeMode,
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
            transport: DeviceHelpTransport.forDemo(
              debugBuild: kDebugMode,
              hostResolver: () => state.localData.serverHost,
            ),
            onNightModeChanged: _applyNightMode,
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
    this.onNightModeChanged,
  });

  final List<Book> books;
  final LocalData data;
  final ProgressRepository progress;
  final Narration narration;
  final PhoneSpeech speech;
  final HelpTransport transport;
  final ValueChanged<bool>? onNightModeChanged;

  @override
  State<LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends State<LibraryView> {
  var _opening = false;

  Future<void> _open(Book book, {bool resume = false}) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => PlayerView(
            book: book,
            autoPlay: resume,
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
    final narration = widget.narration;
    final wake = narration is WakePhrase ? narration as WakePhrase : null;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          void update(VoidCallback save) {
            try {
              save();
              refresh(() {});
            } on Exception {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('The setting could not be saved.'),
                ),
              );
            }
          }

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    title: const Text('Night mode'),
                    secondary: const Icon(Icons.dark_mode_outlined),
                    value:
                        widget.data.nightMode ??
                        (Theme.of(context).brightness == Brightness.dark),
                    onChanged: (value) => update(() {
                      widget.data.setNightMode(value);
                      widget.onNightModeChanged?.call(value);
                    }),
                  ),
                  if (wake != null)
                    SwitchListTile(
                      title: const Text('Active Listening'),
                      subtitle: const Text(
                        'Say “Hey Jarvis” during narration.',
                      ),
                      secondary: const Icon(Icons.mic_none_rounded),
                      value: widget.data.wakeEnabled,
                      onChanged: (value) => update(() {
                        widget.data.setWakeEnabled(value);
                        if (value) unawaited(_requestWakePermission(wake));
                      }),
                    ),
                  SwitchListTile(
                    title: const Text('Rewind after spoken help'),
                    subtitle: const Text(
                      'Resume narration five seconds earlier.',
                    ),
                    value: widget.data.rewindEnabled,
                    onChanged: (value) =>
                        update(() => widget.data.setRewindEnabled(value)),
                  ),
                  ListTile(
                    title: const Text('Help response language'),
                    subtitle: const Text(
                      'Default language for answers and definitions.',
                    ),
                    trailing: DropdownButton<String>(
                      value: widget.data.preferredLanguage,
                      onChanged: (value) {
                        if (value != null) {
                          update(() => widget.data.setPreferredLanguage(value));
                        }
                      },
                      items: [
                        for (final lang in LocalData.supportedResponseLanguages)
                          DropdownMenuItem(
                            value: lang.code,
                            child: Text(lang.label),
                          ),
                      ],
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.wifi_tethering_rounded),
                    title: const Text('Backend server host'),
                    subtitle: Text(
                      widget.data.serverHost.isEmpty
                          ? 'Default ($demoServiceHost)'
                          : widget.data.serverHost,
                    ),
                    onTap: () async {
                      final edited = await _editServerHost(
                        context,
                        widget.data.serverHost,
                      );
                      if (edited != null) {
                        update(() => widget.data.setServerHost(edited));
                      }
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<String?> _editServerHost(BuildContext context, String current) =>
      showDialog<String>(
        context: context,
        builder: (context) => _ServerHostDialog(initialHost: current),
      );

  Future<void> _requestWakePermission(WakePhrase wake) async {
    try {
      await wake.requestWakePermission();
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Microphone access is unavailable.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final shelf = [
      for (final book in widget.books)
        (book: book, progress: widget.progress.read(book.key)),
    ];
    final active =
        shelf.where((item) {
          final position = item.progress?.positionMs ?? 0;
          return position > 0 && position < item.book.durationMs;
        }).toList()..sort(
          (a, b) => (b.progress!.updatedAt ?? 0).compareTo(
            a.progress!.updatedAt ?? 0,
          ),
        );
    final featured = active.firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Icon(Icons.auto_stories_outlined),
            SizedBox(width: 8),
            Text('LoreFlow', style: TextStyle(fontFamily: 'Literata')),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Listening settings',
            onPressed: _settings,
            icon: const Icon(Icons.tune_rounded),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
              children: [
                Text('Your library', style: theme.textTheme.displaySmall),
                const SizedBox(height: 8),
                Text(
                  shelf.length == 1
                      ? '1 audiobook'
                      : '${shelf.length} audiobooks',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (featured != null) ...[
                  const SizedBox(height: 28),
                  _ResumePanel(
                    book: featured.book,
                    position: featured.progress!.positionMs,
                    onResume: _opening
                        ? null
                        : () => _open(featured.book, resume: true),
                  ),
                ],
                const SizedBox(height: 30),
                if (shelf.isEmpty)
                  const Text('This build has no bundled audiobooks.')
                else ...[
                  if (featured != null) ...[
                    Text('Audiobooks', style: theme.textTheme.titleLarge),
                    const SizedBox(height: 14),
                  ],
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 16.0;
                      final columns = constraints.maxWidth >= 290 ? 2 : 1;
                      final width =
                          (constraints.maxWidth - gap * (columns - 1)) /
                          columns;
                      return Column(
                        spacing: 20,
                        children: [
                          for (
                            var start = 0;
                            start < shelf.length;
                            start += columns
                          )
                            IntrinsicHeight(
                              child: Row(
                                spacing: gap,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (final item
                                      in shelf.skip(start).take(columns))
                                    SizedBox(
                                      width: width,
                                      child: _LibraryTile(
                                        book: item.book,
                                        position:
                                            item.progress?.positionMs ?? 0,
                                        onTap: _opening
                                            ? null
                                            : () => _open(item.book),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ResumePanel extends StatelessWidget {
  const _ResumePanel({
    required this.book,
    required this.position,
    required this.onResume,
  });

  final Book book;
  final int position;
  final VoidCallback? onResume;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.primaryContainer,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Continue listening',
              style: theme.textTheme.titleMedium?.copyWith(
                color: colors.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                SizedBox(width: 68, child: BookCover(book: book)),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    book.title,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: colors.onPrimaryContainer,
                      height: 1.2,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            LinearProgressIndicator(
              value: position / book.durationMs,
              backgroundColor: colors.outlineVariant,
              borderRadius: BorderRadius.circular(4),
              minHeight: 4,
              semanticsLabel: 'Position in audiobook',
            ),
            const SizedBox(height: 8),
            Text(
              '${timeLabel(position)} of ${timeLabel(book.durationMs)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onResume,
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Resume'),
            ),
          ],
        ),
      ),
    );
  }
}

class _LibraryTile extends StatelessWidget {
  const _LibraryTile({
    required this.book,
    required this.position,
    required this.onTap,
  });

  final Book book;
  final int position;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = position >= book.durationMs
        ? 'At end'
        : position > 0
        ? 'At ${timeLabel(position)}'
        : durationLabel(book.durationMs);
    return Material(
      color: colors.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BookCover(book: book, radius: 0),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        book.title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontFamily: 'Literata',
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      book.author,
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      status,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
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
    this.autoPlay = false,
  });

  final Book book;
  final bool autoPlay;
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
  StreamSubscription<WakeEvent>? _wakeEvents;
  WakePhrase? _wake;
  var _wakeEnabled = false;
  var _wakeStatus = WakeStatus.idle;
  int? _wakeRun;
  var _covered = false;
  var _playbackActions = 0;
  var _ready = false;
  var _closing = false;
  var _mayPop = false;
  var _failed = false;
  double? _scrub;
  final _helpPanelKey = GlobalKey();
  HelpTurn? _visibleTurn;
  HelpPhase? _visibleHelpPhase;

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
      responseLanguage: () {
        final code = widget.data.preferredLanguage;
        return code == 'en' ? null : code;
      },
      saveAnswer: _saveHelp,
    );
    WidgetsBinding.instance.addObserver(this);
    final narration = widget.narration;
    if (narration is WakePhrase) {
      _wake = narration as WakePhrase;
      _wakeEnabled = widget.data.wakeEnabled;
      _wakeEvents = _wake!.wakeEvents.listen(
        _onWake,
        onError: (Object _) {
          if (mounted) setState(() => _wakeStatus = WakeStatus.unavailable);
        },
      );
    }
    _playbackEvents = _playback.changes.listen((cause) {
      if (cause == PlaybackCause.failed) _failed = true;
      if (mounted) setState(() {});
    });
    _helpEvents = _help.changes.listen((_) {
      if (!mounted) return;
      final turn = _help.turn;
      final phase = turn?.phase;
      final reveal =
          turn != null &&
          (!identical(turn, _visibleTurn) ||
              (phase != _visibleHelpPhase &&
                  (phase == HelpPhase.capture || phase == HelpPhase.entry)));
      setState(() {
        _visibleTurn = turn;
        _visibleHelpPhase = phase;
      });
      if (reveal) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final panel = _helpPanelKey.currentContext;
          if (!mounted ||
              panel == null ||
              !identical(turn, _help.turn) ||
              phase != turn.phase) {
            return;
          }
          unawaited(
            Scrollable.ensureVisible(
              panel,
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
              duration: MediaQuery.disableAnimationsOf(panel)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              curve: Curves.easeOut,
            ),
          );
        });
      }
    });
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await _playback.open();
      if (!mounted || _closing) return;
      setState(() => _ready = true);
      unawaited(_loadGraph());
      if (_wakeEnabled) unawaited(_configureWake());
      if (widget.autoPlay) await _action(_help.play);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _loadGraph() async {
    final graph = await loadCharacterGraph(rootBundle.loadString, widget.book);
    if (mounted && !_closing) setState(() => _graph = graph);
  }

  CharacterGraph _graph = CharacterGraph.empty;

  Future<void> _exit() async {
    if (_closing) return;
    setState(() => _closing = true);
    unawaited(_configureWake());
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
    _playbackActions++;
    unawaited(_configureWake());
    try {
      await operation();
    } catch (_) {
      if (mounted && !_closing)
        _message('The audio player could not finish this action.');
    } finally {
      _playbackActions--;
      if (mounted) unawaited(_configureWake());
    }
  }

  bool get _playerVisible =>
      _ready &&
      !_closing &&
      !_covered &&
      _scrub == null &&
      _playbackActions == 0;

  Future<void> _configureWake() async {
    final wake = _wake;
    if (wake == null || !_ready) return;
    if (!_wakeEnabled || !_playerVisible) _wakeRun = null;
    try {
      await wake.configureWake(
        _playback.id,
        enabled: _wakeEnabled,
        visible: _playerVisible,
      );
    } on Exception {
      if (mounted) setState(() => _wakeStatus = WakeStatus.unavailable);
    }
  }

  void _onWake(WakeEvent event) {
    if (!mounted || !_wakeEnabled || event.sessionId != _playback.id) return;
    if (event.status == WakeStatus.detected) {
      if (event.run == null ||
          event.run != _wakeRun ||
          !_playerVisible ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      setState(() {
        _wakeRun = null;
        _wakeStatus = WakeStatus.idle;
      });
      unawaited(_help.ask(wakeRun: event.run));
      return;
    }
    setState(() {
      _wakeStatus = event.status;
      _wakeRun = event.status == WakeStatus.listening ? event.run : null;
    });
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
    unawaited(_wakeEvents?.cancel());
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
    _covered = true;
    unawaited(_configureWake());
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
    if (!mounted || _closing) return;
    _covered = false;
    if (mode != null) {
      await _action(() => _help.recap(mode));
    } else {
      unawaited(_configureWake());
    }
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

  Future<void> _openNotebook() async {
    _covered = true;
    unawaited(_configureWake());
    final position = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (context) =>
            NotebookView(data: widget.data, playback: _playback),
      ),
    );
    if (!mounted || _closing) return;
    _covered = false;
    if (position != null) {
      await _action(() => _help.seek(position));
    } else {
      unawaited(_configureWake());
    }
  }

  Future<void> _openCharacterGraph() async {
    _covered = true;
    unawaited(_configureWake());
    final request = await Navigator.of(context).push<GraphAskRequest>(
      MaterialPageRoute(
        builder: (context) => CharacterGraphView(
          bookTitle: widget.book.title,
          graph: _graph,
          positionMs: _playback.positionMs,
        ),
      ),
    );
    if (!mounted || _closing) return;
    _covered = false;
    unawaited(_configureWake());
    if (request == null) return;
    await _action(
      () => _help.ask(
        typed: true,
        question: request.question,
        graphEntities: request.entities,
      ),
    );
    if (request.submitNow && mounted && !_closing) {
      await _action(() => _help.submitText(request.question));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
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
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final jacketWidth = (constraints.maxHeight * .41).clamp(
                    150.0,
                    318.0,
                  );
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: jacketWidth,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colors.tertiaryContainer,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: BookCover(book: book, radius: 10),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          book.title,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${book.author} · Read by ${book.narrator}',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 18),
                        if (_failed)
                          const Text(
                            'This recording could not be played. Open the title again from the library.',
                          )
                        else if (!_ready)
                          const LinearProgressIndicator(),
                        if (ready) ...[
                          Text(
                            book.chapterAt(position).label,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                          Slider(
                            label: timeLabel(
                              (_scrub ?? position.toDouble()).round(),
                            ),
                            semanticFormatterCallback: (value) =>
                                'Seek to ${timeLabel(value.round())}',
                            value: _scrub ?? position.toDouble(),
                            max: book.durationMs.toDouble(),
                            onChangeStart: (value) {
                              setState(() => _scrub = value);
                              unawaited(_configureWake());
                            },
                            onChanged: (value) =>
                                setState(() => _scrub = value),
                            onChangeEnd: (value) async {
                              await _action(() => _help.seek(value.round()));
                              if (mounted) {
                                setState(() => _scrub = null);
                                unawaited(_configureWake());
                              }
                            },
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                timeLabel(
                                  (_scrub ?? position.toDouble()).round(),
                                ),
                              ),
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
                              const SizedBox(width: 18),
                              IconButton(
                                tooltip: 'Forward 10 seconds',
                                onPressed: () =>
                                    _action(() => _help.seek(position + 10000)),
                                icon: const Icon(Icons.forward_10_rounded),
                                iconSize: 30,
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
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
                                style: FilledButton.styleFrom(
                                  backgroundColor: colors.tertiaryContainer,
                                  foregroundColor: colors.onTertiaryContainer,
                                ),
                                onPressed: _help.working
                                    ? null
                                    : () => _help.ask(),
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
                              OutlinedButton.icon(
                                onPressed: _openCharacterGraph,
                                icon: const Icon(Icons.hub_outlined),
                                label: const Text('Characters'),
                              ),
                            ],
                          ),
                          if (_wake != null && _wakeEnabled)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    _wakeStatus == WakeStatus.unavailable
                                        ? Icons.mic_off_rounded
                                        : Icons.graphic_eq_rounded,
                                    size: 18,
                                    color: _wakeStatus == WakeStatus.unavailable
                                        ? colors.error
                                        : colors.primary,
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Semantics(
                                      liveRegion: true,
                                      child: Text(
                                        switch (_wakeStatus) {
                                          WakeStatus.listening =>
                                            'Listening for “Hey Jarvis”',
                                          WakeStatus.starting =>
                                            'Starting voice activation…',
                                          WakeStatus.unavailable =>
                                            'Voice activation unavailable',
                                          WakeStatus.detected =>
                                            'Hey Jarvis heard',
                                          WakeStatus.idle =>
                                            'Active listening on',
                                        },
                                        textAlign: TextAlign.center,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color:
                                                  _wakeStatus ==
                                                      WakeStatus.unavailable
                                                  ? colors.error
                                                  : colors.onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (turn != null) ...[
                            const SizedBox(height: 20),
                            KeyedSubtree(
                              key: _helpPanelKey,
                              child: _HelpPanel(
                                key: ObjectKey(turn),
                                turn: turn,
                                help: _help,
                                onSave: () => _saveHelp(turn),
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  );
                },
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
      color: Theme.of(context).colorScheme.surfaceContainerLow,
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
              HelpPhase.capture => Semantics(
                liveRegion: true,
                child: Text(
                  turn.listening ? 'Listening…' : 'Opening microphone…',
                ),
              ),
              HelpPhase.waiting => Text(
                turn.mode == HelpMode.question
                    ? 'Getting story help…'
                    : 'Preparing your recap…',
              ),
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
                          style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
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
                          style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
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

class _ServerHostDialog extends StatefulWidget {
  const _ServerHostDialog({required this.initialHost});

  final String initialHost;

  @override
  State<_ServerHostDialog> createState() => _ServerHostDialogState();
}

class _ServerHostDialogState extends State<_ServerHostDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialHost,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Backend server host'),
    content: TextField(
      controller: _controller,
      keyboardType: TextInputType.url,
      autofocus: true,
      decoration: const InputDecoration(
        labelText: 'Laptop IP or hostname',
        hintText: 'e.g. 192.168.43.15 (blank = default)',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, ''),
        child: const Text('Reset'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text.trim()),
        child: const Text('Save'),
      ),
    ],
  );
}
