import 'dart:async';

import 'package:flutter/material.dart';

import 'help_session.dart';
import 'local_data.dart';
import 'listening_theme.dart';
import 'playback.dart';
import 'time_labels.dart';

class NotebookView extends StatefulWidget {
  const NotebookView({super.key, required this.data, required this.playback});

  final LocalData data;
  final PlaybackSession playback;

  @override
  State<NotebookView> createState() => _NotebookViewState();
}

class _NotebookViewState extends State<NotebookView> {
  late final StreamSubscription<PlaybackCause> _playbackEvents;
  late int _lastCutoff;
  var _older = false;
  String? _selected;
  DialogRoute<_Draft>? _editRoute;
  NotebookEntry? _editing;

  @override
  void initState() {
    super.initState();
    _lastCutoff = widget.playback.positionMs;
    _playbackEvents = widget.playback.changes.listen((_) {
      final cutoff = widget.playback.positionMs;
      if (mounted && cutoff != _lastCutoff) {
        setState(() => _lastCutoff = cutoff);
        final editing = _editing;
        final route = _editRoute;
        if (!_older &&
            editing != null &&
            route?.isActive == true &&
            (editing.anchorMs > cutoff ||
                editing.sources.any((source) => source.endMs > cutoff))) {
          route!.navigator?.removeRoute(route);
        }
      }
    });
  }

  @override
  void dispose() {
    unawaited(_playbackEvents.cancel());
    super.dispose();
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _newNote() async {
    _Draft draft = (text: '', theory: false);
    final playback = widget.playback;
    final position = playback.positionMs;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = newIdentity();
    while (mounted) {
      final next = await showDialog<_Draft>(
        context: context,
        builder: (context) =>
            _WriteNote(initial: draft.text, theory: draft.theory),
      );
      if (!mounted || next == null) return;
      draft = next;
      try {
        widget.data.saveNote(
          NotebookEntry(
            id: id,
            book: playback.book.key,
            kind: draft.theory ? NoteKind.theory : NoteKind.personal,
            chapterLabel: playback.book.chapterAt(position).label,
            anchorMs: position,
            cutoffMs: position,
            createdAt: now,
            editedAt: DateTime.now().millisecondsSinceEpoch,
            userText: draft.text,
          ),
        );
        setState(() {});
        _message('Note saved.');
        return;
      } on Exception {
        _message('The note could not be saved. Try again.');
      }
    }
  }

  Future<void> _showOlder() async {
    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Notes from a different edition'),
        content: const Text(
          'These timestamps refer to an earlier recording. The notes may contain parts you have yet to reach in this edition.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Back'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('View notes'),
          ),
        ],
      ),
    );
    if (open == true && mounted) setState(() => _older = true);
  }

  Future<void> _edit(NotebookEntry entry) async {
    final personal =
        entry.kind == NoteKind.personal || entry.kind == NoteKind.theory;
    final route = DialogRoute<_Draft>(
      context: context,
      builder: (context) => _WriteNote(
        initial: personal ? entry.userText ?? '' : entry.annotation ?? '',
        title: personal ? 'Edit note' : 'Personal annotation',
        showTheory: false,
      ),
    );
    _editRoute = route;
    _editing = entry;
    final draft = await Navigator.of(context, rootNavigator: true).push(route);
    _editRoute = null;
    _editing = null;
    if (!mounted || draft == null) return;
    try {
      widget.data.editNote(
        entry,
        draft.text,
        DateTime.now().millisecondsSinceEpoch,
      );
      setState(() {});
    } on Exception {
      _message('The edit could not be saved.');
    }
  }

  Future<void> _delete(NotebookEntry entry) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this entry?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (remove != true || !mounted) return;
    try {
      widget.data.deleteNote(entry);
      setState(() => _selected = null);
    } on Exception {
      _message('The notebook entry could not be deleted.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.playback.book;
    final page = widget.data.notebook(book.key, widget.playback.positionMs);
    final entries = _older ? widget.data.olderNotes(book.key) : page.entries;
    final detail = entries.where((entry) => entry.id == _selected).firstOrNull;
    final canPop = !_older && detail == null;
    void back() {
      if (detail != null || _selected != null) {
        setState(() => _selected = null);
      } else if (_older) {
        setState(() => _older = false);
      } else {
        Navigator.of(context).pop();
      }
    }

    return PopScope<int>(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back',
            onPressed: back,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          title: Text(_older ? 'Earlier edition' : 'Notebook'),
          actions: [
            if (!_older && detail == null)
              IconButton(
                tooltip: 'New note',
                onPressed: _newNote,
                icon: const Icon(Icons.add_rounded),
              ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 30),
                children: [
                  if (detail case final entry?)
                    _NoteDetail(
                      entry: entry,
                      edit: () => _edit(entry),
                      delete: () => _delete(entry),
                      jumpToSource:
                          !_older &&
                              entry.kind == NoteKind.question &&
                              entry.answer != null
                          ? (position) => Navigator.of(context).pop(position)
                          : null,
                    )
                  else ...[
                    Row(
                      children: [
                        SizedBox(width: 48, child: BookCover(book: book)),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            book.title,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    if (entries.isEmpty && (_older || page.hiddenCount == 0))
                      Text(
                        _older
                            ? 'No notes yet.'
                            : 'Save an answer or add a note as you listen.',
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    for (final (index, entry) in entries.indexed) ...[
                      if (index > 0) const Divider(height: 1),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          entry.kind == NoteKind.theory
                              ? Icons.lightbulb_outline_rounded
                              : Icons.bookmark_border_rounded,
                        ),
                        title: Text(
                          entry.userText ?? _noteKind(entry.kind),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${_noteKind(entry.kind)} · ${timeLabel(entry.anchorMs)}',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => setState(() => _selected = entry.id),
                      ),
                    ],
                    if (!_older && page.hiddenCount > 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          '${page.hiddenCount} hidden until you reach their place in the story.',
                        ),
                      ),
                    if (!_older && page.olderCount > 0)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton(
                          onPressed: _showOlder,
                          child: const Text('Notes from a different edition'),
                        ),
                      ),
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

String _noteKind(NoteKind kind) => switch (kind) {
  NoteKind.question => 'Question',
  NoteKind.recapRecent => 'Last minute recap',
  NoteKind.recapStory => 'Story so far',
  NoteKind.personal => 'Personal note',
  NoteKind.theory => 'Theory',
};

class _NoteDetail extends StatelessWidget {
  const _NoteDetail({
    required this.entry,
    required this.edit,
    required this.delete,
    required this.jumpToSource,
  });

  final NotebookEntry entry;
  final VoidCallback edit;
  final VoidCallback delete;
  final ValueChanged<int>? jumpToSource;

  @override
  Widget build(BuildContext context) {
    final heading = Theme.of(context).textTheme.titleMedium;
    final jump = jumpToSource;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_noteKind(entry.kind), style: heading),
        Text('${entry.chapterLabel} · Saved at ${timeLabel(entry.anchorMs)}'),
        if (entry.userText case final text?)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: SelectableText(text),
          ),
        if (entry.answer case final answer?) ...[
          const SizedBox(height: 16),
          Text('Saved answer', style: heading),
          SelectableText(answer),
        ],
        if (entry.sources.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Sources', style: heading),
          Column(
            spacing: jump == null ? 0 : 8,
            children: [
              for (final source in entry.sources)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${source.chapterLabel} · ${timeLabel(source.startMs)}',
                      ),
                    ),
                    if (jump != null)
                      TextButton(
                        onPressed: () => jump(source.startMs),
                        child: Text(
                          'Jump',
                          semanticsLabel:
                              'Jump to ${source.chapterLabel} at ${timeLabel(source.startMs)}',
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ],
        if (entry.annotation case final annotation?
            when annotation.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Personal annotation', style: heading),
          SelectableText(annotation),
        ],
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(onPressed: edit, child: const Text('Edit writing')),
            TextButton(onPressed: delete, child: const Text('Delete')),
          ],
        ),
      ],
    );
  }
}

typedef _Draft = ({String text, bool theory});

class _WriteNote extends StatefulWidget {
  const _WriteNote({
    this.initial = '',
    this.theory = false,
    this.showTheory = true,
    this.title = 'New note',
  });

  final String initial;
  final bool theory;
  final bool showTheory;
  final String title;

  @override
  State<_WriteNote> createState() => _WriteNoteState();
}

class _WriteNoteState extends State<_WriteNote> {
  late final _text = TextEditingController(text: widget.initial);
  late var _theory = widget.theory;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    scrollable: true,
    content: Column(
      children: [
        TextField(
          controller: _text,
          autofocus: true,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(labelText: 'Your writing'),
          onChanged: (_) => setState(() {}),
        ),
        if (widget.showTheory)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Mark as Theory'),
            value: _theory,
            onChanged: (value) => setState(() => _theory = value ?? false),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _text.text.trim().isEmpty
            ? null
            : () => Navigator.pop<_Draft>(context, (
                text: _text.text.trim(),
                theory: _theory,
              )),
        child: const Text('Save'),
      ),
    ],
  );
}
