import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import '../data/ink.dart';
import 'package:pdf_document/pdf_document.dart' show pdfSliceInkStrokes;

double _distance(Offset p, Offset a, Offset b) {
  final v = b - a, length = v.distanceSquared;
  if (length < 1e-12) return (p - a).distance;
  final t = (((p - a).dx * v.dx + (p - a).dy * v.dy) / length).clamp(0.0, 1.0);
  return (p - (a + v * t)).distance;
}

double _segmentDistance(Offset a, Offset b, Offset c, Offset d) {
  final r = b - a, s = d - c;
  final cross = r.dx * s.dy - r.dy * s.dx;
  if (cross.abs() > 1e-12) {
    final v = c - a;
    final t = (v.dx * s.dy - v.dy * s.dx) / cross;
    final u = (v.dx * r.dy - v.dy * r.dx) / cross;
    if (t >= 0 && t <= 1 && u >= 0 && u <= 1) return 0;
  }
  return [
    _distance(a, c, d),
    _distance(b, c, d),
    _distance(c, a, b),
    _distance(d, a, b),
  ].reduce(math.min);
}

bool inkHitsSegment(InkStroke s, Offset a, Offset b, double radius) {
  final p = s.points;
  if (s.pointCount == 1) {
    return _distance(Offset(p[0], p[1]), a, b) <= radius + s.width;
  }
  for (var i = 3; i < p.length; i += 3) {
    if (_segmentDistance(
          Offset(p[i - 3], p[i - 2]),
          Offset(p[i], p[i + 1]),
          a,
          b,
        ) <=
        radius + s.width) {
      return true;
    }
  }
  return false;
}

// Match the ribbon painter's round samples and tapered segments.
bool _eraserHitsInk(InkStroke stroke, Offset from, Offset to, double radius) {
  final points = stroke.points;
  var previous = Offset(points[0], points[1]);
  var previousRadius = stroke.radiusAt(0);
  if (_distance(previous, from, to) <= radius + previousRadius) return true;
  for (var i = 1; i < stroke.pointCount; i++) {
    final current = Offset(points[i * 3], points[i * 3 + 1]);
    final currentRadius = stroke.radiusAt(i);
    if (_distance(current, from, to) <= radius + currentRadius) return true;

    final tangent = current - previous;
    final length = tangent.distance;
    if (length >= 1e-6 &&
        _segmentDistance(previous, current, from, to) <=
            radius + math.max(previousRadius, currentRadius)) {
      final normal = Offset(-tangent.dy, tangent.dx) / length;
      final corners = [
        previous - normal * previousRadius,
        current - normal * currentRadius,
        current + normal * currentRadius,
        previous + normal * previousRadius,
      ];
      var inside = true;
      for (var j = 0; j < corners.length; j++) {
        final a = corners[j], b = corners[(j + 1) % corners.length];
        if (_segmentDistance(from, to, a, b) <= radius) return true;
        final edge = b - a, relative = from - a;
        inside = inside && edge.dx * relative.dy >= edge.dy * relative.dx;
      }
      if (inside) return true;
    }
    previous = current;
    previousRadius = currentRadius;
  }
  return false;
}

bool inkSweepHitsRect(Offset from, Offset to, Rect rect, double radius) {
  if (rect.contains(from) || rect.contains(to)) return true;
  final corners = [
    rect.topLeft,
    rect.topRight,
    rect.bottomRight,
    rect.bottomLeft,
  ];
  for (var i = 0; i < corners.length; i++) {
    if (_segmentDistance(
          from,
          to,
          corners[i],
          corners[(i + 1) % corners.length],
        ) <=
        radius) {
      return true;
    }
  }
  return false;
}

/// Provisional remainders live in the overlay, not PDF revisions or the journal.
/// A complete eraser gesture lands as one durable/undoable edit.
class InkEraserGesture {
  InkEraserGesture(
    this.controller,
    this.page,
    this.radius, {
    this.wholeStroke = false,
  });
  final InkController controller;
  final String page;
  final double radius;
  final bool wholeStroke;
  final _original = <String, InkStroke>{}, _pieces = <String, InkStroke>{};
  Offset? _last;
  void add(Offset point) {
    final from = _last ?? point;
    _last = point;
    final rect = Rect.fromPoints(from, point).inflate(radius);
    final candidates = [
      ...controller.index
          .query(page, rect)
          .where((s) => !controller.hidden.contains(s.id)),
      ...controller.preview
          .query(page, rect)
          .where((s) => _pieces.containsKey(s.id)),
    ];
    for (final s in candidates) {
      if (_original.containsKey(s.id)) continue;
      if (!_eraserHitsInk(s, from, point, radius)) continue;
      if (wholeStroke) {
        for (final part in controller.index.group(s.group)) {
          _original[part.id] = part;
          controller.hide(part, true);
        }
        continue;
      }
      final p = s.points;
      final sliced = pdfSliceInkStrokes(
        [
          [for (var i = 0; i < p.length; i += 3) (p[i], p[i + 1])],
        ],
        [
          [for (var i = 2; i < p.length; i += 3) p[i]],
        ],
        (from.dx, from.dy),
        (point.dx, point.dy),
        radius + s.width * .8,
      );
      if (sliced != null) {
        if (_pieces.remove(s.id) != null) {
          controller.clearPreview([s.id]);
        } else {
          _original[s.id] = s;
          controller.hide(s, true);
        }
        for (var i = 0; i < sliced.strokes.length; i++) {
          final points = sliced.strokes[i], pressures = sliced.pressures?[i];
          final atStart = points.first == (p[0], p[1]);
          final atEnd = points.last == (p[p.length - 3], p[p.length - 2]);
          final fragment = InkStroke(
            id: newInkId(),
            page: s.page,
            order: s.order,
            color: s.color,
            width: s.width,
            group: s.group,
            capStart: atStart ? s.capStart : true,
            capEnd: atEnd ? s.capEnd : true,
            startDirection: atStart ? s.startDirection : null,
            endDirection: atEnd ? s.endDirection : null,
            points: Float32List.fromList([
              for (var j = 0; j < points.length; j++) ...[
                points[j].$1,
                points[j].$2,
                pressures?[j] ?? .5,
              ],
            ]),
          );
          _pieces[fragment.id] = fragment;
          controller.showPreview(fragment);
        }
      }
    }
  }

  void finish({bool cancel = false}) {
    try {
      if (!cancel && _original.isNotEmpty) {
        controller.apply(
          wholeStroke
              ? InkEdit(remove: _original.values)
              : _separateRemainders(),
        );
      }
    } finally {
      controller.clearPreview(_pieces.keys);
      for (final s in _original.values) {
        controller.hide(s, false);
      }
      _pieces.clear();
      _original.clear();
    }
  }

  InkEdit _separateRemainders() {
    final remove = Map.of(_original);
    final add = <InkStroke>[];
    final piecesByGroup = <String, List<InkStroke>>{};
    for (final piece in _pieces.values) {
      (piecesByGroup[piece.group] ??= []).add(piece);
    }
    for (final group in _original.values.map((s) => s.group).toSet()) {
      final remaining = <InkStroke>{
        ...?piecesByGroup[group],
        for (final chunk in controller.index.group(group))
          if (!_original.containsKey(chunk.id)) chunk,
      };
      final ends = <(String, double, double), List<InkStroke>>{};
      Iterable<(String, double, double)> joints(InkStroke s) sync* {
        final p = s.points;
        if (!s.capStart) yield (s.page, p[0], p[1]);
        if (!s.capEnd) yield (s.page, p[p.length - 3], p[p.length - 2]);
      }

      for (final chunk in remaining) {
        for (final joint in joints(chunk)) {
          (ends[joint] ??= []).add(chunk);
        }
      }
      // Only uncapped chunk boundaries belong to the same physical remainder.
      while (remaining.isNotEmpty) {
        final root = remaining.first;
        final connected = [root];
        remaining.remove(root);
        for (var i = 0; i < connected.length; i++) {
          final chunk = connected[i];
          for (final joint in joints(chunk)) {
            for (final neighbour in ends.remove(joint) ?? const <InkStroke>[]) {
              if (remaining.remove(neighbour)) connected.add(neighbour);
            }
          }
          if (!_pieces.containsKey(chunk.id)) remove[chunk.id] = chunk;
          add.add(chunk.transform(group: root.id));
        }
      }
    }
    return InkEdit(add: add, remove: remove.values);
  }
}

class InkMoveGesture {
  InkMoveGesture(this.controller)
    : original = [for (final id in controller.selected) ?controller.index[id]] {
    for (final s in original) {
      controller.hide(s, true);
    }
    update(Offset.zero);
  }
  final InkController controller;
  final List<InkStroke> original;
  List<InkStroke> moved = [];
  Offset delta = Offset.zero;
  bool _changed = false;

  void update(
    Offset value, {
    Offset origin = Offset.zero,
    double scaleX = 1,
    double scaleY = 1,
    double rotation = 0,
  }) {
    final changed =
        value != Offset.zero || scaleX != 1 || scaleY != 1 || rotation != 0;
    final next = changed
        ? [
            for (final stroke in original)
              stroke.transform(
                origin: origin,
                delta: value,
                scaleX: scaleX,
                scaleY: scaleY,
                rotation: rotation,
              ),
          ]
        : original;
    delta = value;
    _changed = changed;
    controller.clearPreview(moved.map((s) => s.id));
    moved = next;
    for (final s in moved) {
      controller.showPreview(s);
    }
  }

  void finish({bool cancel = false}) {
    try {
      if (!cancel && _changed) {
        controller.apply(InkEdit(add: moved, remove: original));
        controller.select(moved.map((s) => s.id));
      }
    } finally {
      controller.clearPreview(moved.map((s) => s.id));
      for (final s in original) {
        controller.hide(s, false);
      }
    }
  }
}
