import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'library.dart';
import 'time_labels.dart';

typedef GraphAskRequest = ({
  String question,
  List<String> entities,
  bool submitNow,
});

final class GraphNode {
  const GraphNode({
    required this.id,
    required this.canonicalName,
    required this.kind,
    required this.firstSeenMs,
  });

  final String id;
  final String canonicalName;
  final String kind;
  final int firstSeenMs;
}

final class GraphAlias {
  const GraphAlias({
    required this.nodeId,
    required this.surfaceForm,
    required this.revealedAtMs,
  });

  final String nodeId;
  final String surfaceForm;
  final int revealedAtMs;
}

final class GraphEdge {
  const GraphEdge({
    required this.id,
    required this.fromId,
    required this.toId,
    required this.relation,
    required this.passageId,
    required this.verbatim,
    required this.chapterLabel,
    required this.endMs,
  });

  final String id;
  final String fromId;
  final String toId;
  final String relation;
  final String passageId;
  final String verbatim;
  final String chapterLabel;
  final int endMs;
}

final class GraphSnapshot {
  const GraphSnapshot({
    required this.nodes,
    required this.aliasesByNode,
    required this.edges,
  });

  final List<GraphNode> nodes;
  final Map<String, List<String>> aliasesByNode;
  final List<GraphEdge> edges;
}

final class CharacterGraph {
  const CharacterGraph({
    required this.nodes,
    required this.aliases,
    required this.edges,
  });

  static const empty = CharacterGraph(nodes: [], aliases: [], edges: []);

  final List<GraphNode> nodes;
  final List<GraphAlias> aliases;
  final List<GraphEdge> edges;

  bool get isEmpty => nodes.isEmpty;

  GraphSnapshot snapshotAt(int positionMs) {
    final visibleNodes = nodes
        .where((node) => node.firstSeenMs <= positionMs)
        .toList(growable: false);
    final visibleIds = {for (final node in visibleNodes) node.id};
    final aliasesByNode = <String, List<String>>{};
    for (final alias in aliases) {
      if (alias.revealedAtMs <= positionMs &&
          visibleIds.contains(alias.nodeId)) {
        final list = aliasesByNode.putIfAbsent(alias.nodeId, () => []);
        if (!list.contains(alias.surfaceForm)) list.add(alias.surfaceForm);
      }
    }
    final visibleEdges = edges
        .where(
          (edge) =>
              edge.endMs <= positionMs &&
              visibleIds.contains(edge.fromId) &&
              visibleIds.contains(edge.toId),
        )
        .toList(growable: false);
    return GraphSnapshot(
      nodes: List.unmodifiable(visibleNodes),
      aliasesByNode: Map.unmodifiable(aliasesByNode),
      edges: List.unmodifiable(visibleEdges),
    );
  }
}

Future<CharacterGraph> loadCharacterGraph(
  Future<String> Function(String asset) readAsset,
  Book book,
) async {
  final assetPath = 'assets/graphs/${book.key.bookId}-${book.key.version}.json';
  final String raw;
  try {
    raw = await readAsset(assetPath);
  } catch (_) {
    return CharacterGraph.empty;
  }
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic> ||
      decoded['manifest_fingerprint'] != book.fingerprint) {
    return CharacterGraph.empty;
  }

  final nodes = <GraphNode>[];
  final nodeIds = <String>{};
  for (final item in (decoded['nodes'] as List? ?? const [])) {
    if (item is! Map<String, dynamic>) continue;
    final id = item['node_id'];
    final name = item['canonical_name'];
    final kind = item['kind'];
    final firstSeen = item['first_seen_ms'];
    if (id is String &&
        name is String &&
        kind is String &&
        firstSeen is int &&
        nodeIds.add(id)) {
      nodes.add(
        GraphNode(
          id: id,
          canonicalName: name,
          kind: kind,
          firstSeenMs: firstSeen,
        ),
      );
    }
  }

  final aliases = <GraphAlias>[];
  for (final item in (decoded['aliases'] as List? ?? const [])) {
    if (item is! Map<String, dynamic>) continue;
    final nodeId = item['node_id'];
    final form = item['surface_form'];
    final revealedAt = item['revealed_at_ms'];
    if (nodeId is String &&
        form is String &&
        revealedAt is int &&
        nodeIds.contains(nodeId)) {
      aliases.add(
        GraphAlias(
          nodeId: nodeId,
          surfaceForm: form,
          revealedAtMs: revealedAt,
        ),
      );
    }
  }

  final edges = <GraphEdge>[];
  for (final item in (decoded['edges'] as List? ?? const [])) {
    if (item is! Map<String, dynamic>) continue;
    final id = item['edge_id'];
    final fromId = item['from_id'];
    final toId = item['to_id'];
    final relation = item['relation'];
    final passageId = item['passage_id'];
    final verbatim = item['verbatim'];
    if (id is! String ||
        fromId is! String ||
        toId is! String ||
        relation is! String ||
        passageId is! String ||
        verbatim is! String) {
      continue;
    }
    final passage = book.passages[passageId];
    if (passage == null ||
        !nodeIds.contains(fromId) ||
        !nodeIds.contains(toId)) {
      continue;
    }
    edges.add(
      GraphEdge(
        id: id,
        fromId: fromId,
        toId: toId,
        relation: relation,
        passageId: passageId,
        verbatim: verbatim,
        chapterLabel: book.chapterById(passage.chapterId).label,
        endMs: passage.endMs,
      ),
    );
  }

  return CharacterGraph(
    nodes: List.unmodifiable(nodes),
    aliases: List.unmodifiable(aliases),
    edges: List.unmodifiable(edges),
  );
}

class CharacterGraphView extends StatefulWidget {
  const CharacterGraphView({
    super.key,
    required this.bookTitle,
    required this.graph,
    required this.positionMs,
  });

  final String bookTitle;
  final CharacterGraph graph;
  final int positionMs;

  @override
  State<CharacterGraphView> createState() => _CharacterGraphViewState();
}

class _CharacterGraphViewState extends State<CharacterGraphView> {
  static const _canvasSize = Size(1240, 1040);
  final _transformController = TransformationController();
  var _fitted = false;
  var _connectedOnly = false;
  var _query = '';

  @override
  void dispose() {
    _transformController.dispose();
    super.dispose();
  }

  void _fitGraph(Size viewport, Map<String, Offset> positions) {
    if (positions.isEmpty || viewport.isEmpty) return;
    var minX = double.infinity;
    var maxX = -double.infinity;
    var minY = double.infinity;
    var maxY = -double.infinity;
    for (final p in positions.values) {
      minX = math.min(minX, p.dx - 96);
      maxX = math.max(maxX, p.dx + 96);
      minY = math.min(minY, p.dy - 48);
      maxY = math.max(maxY, p.dy + 48);
    }
    final boxW = math.max(1.0, maxX - minX);
    final boxH = math.max(1.0, maxY - minY);
    final scale = math.min(
      1.0,
      math.min(viewport.width / boxW, viewport.height / boxH) * 0.94,
    ).clamp(0.45, 1.0);
    final cx = (minX + maxX) / 2;
    final cy = (minY + maxY) / 2;
    final tx = viewport.width / 2 - cx * scale;
    final ty = viewport.height / 2 - cy * scale;
    _transformController.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final snapshot = widget.graph.snapshotAt(widget.positionMs);
    final nodeMap = {for (final n in snapshot.nodes) n.id: n};
    final connectedIds = {
      for (final e in snapshot.edges) ...[e.fromId, e.toId],
    };
    final needle = _query.trim().toLowerCase();
    final displayedNodes = snapshot.nodes
        .where((node) {
          if (_connectedOnly && !connectedIds.contains(node.id)) return false;
          if (needle.isEmpty) return true;
          if (node.canonicalName.toLowerCase().contains(needle)) return true;
          final aliases = snapshot.aliasesByNode[node.id] ?? const [];
          return aliases.any((a) => a.toLowerCase().contains(needle));
        })
        .toList(growable: false);
    final displayedIds = {for (final n in displayedNodes) n.id};
    final displayedEdges = snapshot.edges
        .where(
          (e) =>
              displayedIds.contains(e.fromId) && displayedIds.contains(e.toId),
        )
        .toList(growable: false);
    final positions = _layoutNodes(displayedNodes, displayedEdges);
    final edgeMidpoints = _edgeLabelPositions(displayedEdges, positions);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Character graph'),
            Text(
              '${widget.bookTitle} · through ${timeLabel(widget.positionMs)}',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          if (displayedNodes.isNotEmpty)
            IconButton(
              tooltip: 'Fit graph',
              icon: const Icon(Icons.center_focus_strong_outlined),
              onPressed: () => setState(() => _fitted = false),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: const InputDecoration(
                      hintText: 'Filter characters or aliases',
                      prefixIcon: Icon(Icons.search_rounded),
                      isDense: true,
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: const Text('Connected'),
                  selected: _connectedOnly,
                  onSelected: (value) => setState(() => _connectedOnly = value),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  '${displayedNodes.length} characters · ${displayedEdges.length} connections',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                Text(
                  'Tap a node or edge to ask',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: colors.primary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: displayedNodes.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        widget.graph.isEmpty
                            ? 'No character graph is bundled for this title.'
                            : 'No characters reached yet at ${timeLabel(widget.positionMs)}.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      if (!_fitted) {
                        _fitted = true;
                        _fitGraph(constraints.biggest, positions);
                      }
                      return InteractiveViewer(
                        transformationController: _transformController,
                        constrained: false,
                        boundaryMargin: const EdgeInsets.all(240),
                        minScale: 0.35,
                        maxScale: 2.2,
                        child: SizedBox(
                          width: _canvasSize.width,
                          height: _canvasSize.height,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              CustomPaint(
                                size: _canvasSize,
                                painter: _GraphEdgePainter(
                                  edges: displayedEdges,
                                  positions: positions,
                                  lineColor: colors.outlineVariant,
                                ),
                              ),
                              for (final edge in displayedEdges)
                                if (edgeMidpoints[edge.id] case final midpoint?)
                                  _EdgeLabelChip(
                                    edge: edge,
                                    midpoint: midpoint,
                                    onTap: () => _openEdgeSheet(
                                      edge,
                                      nodeMap[edge.fromId]!,
                                      nodeMap[edge.toId]!,
                                    ),
                                  ),
                              for (final node in displayedNodes)
                                if (positions[node.id] case final center?)
                                  _NodePill(
                                    node: node,
                                    aliases:
                                        snapshot.aliasesByNode[node.id] ??
                                        const [],
                                    center: center,
                                    onTap: () => _openNodeSheet(
                                      node,
                                      snapshot.aliasesByNode[node.id] ??
                                          const [],
                                      displayedEdges
                                          .where(
                                            (e) =>
                                                e.fromId == node.id ||
                                                e.toId == node.id,
                                          )
                                          .toList(growable: false),
                                      nodeMap,
                                    ),
                                  ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Map<String, Offset> _layoutNodes(
    List<GraphNode> nodes,
    List<GraphEdge> edges,
  ) {
    final positions = <String, Offset>{};
    if (nodes.isEmpty) return positions;
    final center = Offset(_canvasSize.width / 2, _canvasSize.height * 0.44);
    if (nodes.length == 1) {
      positions[nodes.first.id] = center;
      return positions;
    }

    final connectedIds = {
      for (final e in edges) ...[e.fromId, e.toId],
    };
    final activeNodes = nodes
        .where((n) => connectedIds.isEmpty || connectedIds.contains(n.id))
        .toList(growable: false);
    final isolatedNodes = nodes
        .where((n) => connectedIds.isNotEmpty && !connectedIds.contains(n.id))
        .toList(growable: false);

    // Place connected nodes on a ring, then run deterministic spring relaxation.
    final radiusX = _canvasSize.width * 0.28;
    final radiusY = _canvasSize.height * 0.28;
    for (var i = 0; i < activeNodes.length; i++) {
      final angle = (2 * math.pi * i) / activeNodes.length - math.pi / 2;
      positions[activeNodes[i].id] = Offset(
        center.dx + radiusX * math.cos(angle),
        center.dy + radiusY * math.sin(angle),
      );
    }

    for (var step = 0; step < 80; step++) {
      final forces = {for (final n in activeNodes) n.id: Offset.zero};
      for (var i = 0; i < activeNodes.length; i++) {
        for (var j = i + 1; j < activeNodes.length; j++) {
          final a = activeNodes[i];
          final b = activeNodes[j];
          final delta = positions[a.id]! - positions[b.id]!;
          final dist = math.max(50.0, delta.distance);
          final repulse = delta / dist * (48000 / (dist * dist));
          forces[a.id] = forces[a.id]! + repulse;
          forces[b.id] = forces[b.id]! - repulse;
        }
      }
      for (final edge in edges) {
        final a = positions[edge.fromId];
        final b = positions[edge.toId];
        if (a == null || b == null) continue;
        final delta = b - a;
        final dist = math.max(1.0, delta.distance);
        final attract = delta / dist * ((dist - 250.0) * 0.08);
        forces[edge.fromId] = forces[edge.fromId]! + attract;
        forces[edge.toId] = forces[edge.toId]! - attract;
      }
      for (final node in activeNodes) {
        final next = positions[node.id]! + forces[node.id]!;
        positions[node.id] = Offset(
          next.dx.clamp(110.0, _canvasSize.width - 110.0),
          next.dy.clamp(70.0, _canvasSize.height - 180.0),
        );
      }
    }

    // Resolve any remaining node-pill bounding-box overlaps.
    const minDx = 178.0;
    const minDy = 78.0;
    for (var pass = 0; pass < 16; pass++) {
      var moved = false;
      for (var i = 0; i < activeNodes.length; i++) {
        for (var j = i + 1; j < activeNodes.length; j++) {
          final aId = activeNodes[i].id;
          final bId = activeNodes[j].id;
          final a = positions[aId]!;
          final b = positions[bId]!;
          final dx = b.dx - a.dx;
          final dy = b.dy - a.dy;
          final overlapX = minDx - dx.abs();
          final overlapY = minDy - dy.abs();
          if (overlapX > 0 && overlapY > 0) {
            moved = true;
            if (overlapX < overlapY) {
              final shift = (dx >= 0 ? 1 : -1) * (overlapX / 2 + 1);
              positions[aId] = Offset(
                (a.dx - shift).clamp(110.0, _canvasSize.width - 110.0),
                a.dy,
              );
              positions[bId] = Offset(
                (b.dx + shift).clamp(110.0, _canvasSize.width - 110.0),
                b.dy,
              );
            } else {
              final shift = (dy >= 0 ? 1 : -1) * (overlapY / 2 + 1);
              positions[aId] = Offset(
                a.dx,
                (a.dy - shift).clamp(70.0, _canvasSize.height - 180.0),
              );
              positions[bId] = Offset(
                b.dx,
                (b.dy + shift).clamp(70.0, _canvasSize.height - 180.0),
              );
            }
          }
        }
      }
      if (!moved) break;
    }

    // Arrange disconnected nodes neatly in a row below the connected graph.
    if (isolatedNodes.isNotEmpty) {
      var maxY = 120.0;
      for (final p in positions.values) {
        maxY = math.max(maxY, p.dy);
      }
      final rowY = math.min(_canvasSize.height - 60.0, maxY + 110.0);
      final totalWidth = (isolatedNodes.length - 1) * 184.0;
      final startX = (_canvasSize.width - totalWidth) / 2;
      for (var i = 0; i < isolatedNodes.length; i++) {
        positions[isolatedNodes[i].id] = Offset(
          (startX + i * 184.0).clamp(110.0, _canvasSize.width - 110.0),
          rowY,
        );
      }
    }
    return positions;
  }

  Map<String, Offset> _edgeLabelPositions(
    List<GraphEdge> edges,
    Map<String, Offset> positions,
  ) {
    final placed = <Offset>[];
    final result = <String, Offset>{};
    for (final edge in edges) {
      final a = positions[edge.fromId];
      final b = positions[edge.toId];
      if (a == null || b == null) continue;
      Offset? chosen;
      for (final t in const [0.5, 0.38, 0.62, 0.28, 0.72]) {
        final candidate = Offset(
          a.dx + (b.dx - a.dx) * t,
          a.dy + (b.dy - a.dy) * t,
        );
        final collides = placed.any(
          (p) => (p.dx - candidate.dx).abs() < 104 && (p.dy - candidate.dy).abs() < 28,
        );
        if (!collides) {
          chosen = candidate;
          break;
        }
      }
      chosen ??= Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
      placed.add(chosen);
      result[edge.id] = chosen;
    }
    return result;
  }

  void _openNodeSheet(
    GraphNode node,
    List<String> aliases,
    List<GraphEdge> edges,
    Map<String, GraphNode> nodeMap,
  ) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final colors = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  node.canonicalName,
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  '${node.kind} · first heard at ${timeLabel(node.firstSeenMs)}',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
                if (aliases.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final alias in aliases)
                        Chip(
                          label: Text(alias),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                if (edges.isEmpty)
                  Text(
                    'No connections established yet at ${timeLabel(widget.positionMs)}.',
                    style: TextStyle(color: colors.onSurfaceVariant),
                  )
                else
                  for (final edge in edges)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${nodeMap[edge.fromId]!.canonicalName} — ${edge.relation} — ${nodeMap[edge.toId]!.canonicalName}',
                      ),
                      subtitle: Text(
                        '${edge.chapterLabel} · ${timeLabel(edge.endMs)}',
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          _openEdgeSheet(
                            edge,
                            nodeMap[edge.fromId]!,
                            nodeMap[edge.toId]!,
                          );
                        },
                        child: const Text('Inspect'),
                      ),
                    ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).pop<GraphAskRequest>((
                      question: 'Who is ${node.canonicalName}?',
                      entities: [node.canonicalName],
                      submitNow: true,
                    ));
                  },
                  icon: const Icon(Icons.question_answer_outlined),
                  label: Text('Ask about ${node.canonicalName}'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openEdgeSheet(GraphEdge edge, GraphNode from, GraphNode to) {
    final pair = [from.canonicalName, to.canonicalName];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final colors = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${from.canonicalName} ↔ ${to.canonicalName}',
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                Chip(
                  label: Text(edge.relation),
                  backgroundColor: colors.tertiaryContainer,
                ),
                const SizedBox(height: 8),
                Text(
                  '“${edge.verbatim}”',
                  style: Theme.of(sheetContext).textTheme.bodyMedium?.copyWith(
                    fontStyle: FontStyle.italic,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${edge.chapterLabel} · ${timeLabel(edge.endMs)}',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ActionChip(
                      label: const Text('Where did they meet?'),
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        Navigator.of(context).pop<GraphAskRequest>((
                          question:
                              'Where did ${from.canonicalName} and ${to.canonicalName} meet?',
                          entities: pair,
                          submitNow: true,
                        ));
                      },
                    ),
                    ActionChip(
                      label: const Text('How are they connected?'),
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        Navigator.of(context).pop<GraphAskRequest>((
                          question:
                              'How are ${from.canonicalName} and ${to.canonicalName} connected?',
                          entities: pair,
                          submitNow: true,
                        ));
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).pop<GraphAskRequest>((
                      question: '',
                      entities: pair,
                      submitNow: false,
                    ));
                  },
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Ask custom question'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _GraphEdgePainter extends CustomPainter {
  const _GraphEdgePainter({
    required this.edges,
    required this.positions,
    required this.lineColor,
  });

  final List<GraphEdge> edges;
  final Map<String, Offset> positions;
  final Color lineColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = lineColor
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;
    for (final edge in edges) {
      final a = positions[edge.fromId];
      final b = positions[edge.toId];
      if (a == null || b == null) continue;
      canvas.drawLine(a, b, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _GraphEdgePainter old) =>
      old.edges != edges ||
      old.positions != positions ||
      old.lineColor != lineColor;
}

class _NodePill extends StatelessWidget {
  const _NodePill({
    required this.node,
    required this.aliases,
    required this.center,
    required this.onTap,
  });

  final GraphNode node;
  final List<String> aliases;
  final Offset center;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isPlaceOrHouse = node.kind == 'house' || node.kind == 'place';
    return Positioned(
      left: center.dx - 76,
      top: center.dy - 24,
      width: 152,
      child: Material(
        color: isPlaceOrHouse
            ? colors.secondaryContainer
            : colors.primaryContainer,
        borderRadius: BorderRadius.circular(20),
        elevation: 2,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  node.canonicalName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: isPlaceOrHouse
                        ? colors.onSecondaryContainer
                        : colors.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (aliases.isNotEmpty)
                  Text(
                    aliases.first,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EdgeLabelChip extends StatelessWidget {
  const _EdgeLabelChip({
    required this.edge,
    required this.midpoint,
    required this.onTap,
  });

  final GraphEdge edge;
  final Offset midpoint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Positioned(
      left: midpoint.dx - 54,
      top: midpoint.dy - 14,
      width: 108,
      child: Center(
        child: Material(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Text(
                edge.relation,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
