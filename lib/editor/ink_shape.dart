import 'dart:math' as math;
import 'dart:ui';

double _segmentDistance(Offset point, Offset start, Offset end) {
  final axis = end - start;
  final delta = point - start;
  final length = axis.distanceSquared;
  if (length == 0) return delta.distance;
  final t = ((delta.dx * axis.dx + delta.dy * axis.dy) / length).clamp(0, 1);
  return (point - start - axis * t.toDouble()).distance;
}

/// Fits simple shapes only after the input handler reports a deliberate hold.
List<Offset>? snapInkShape(List<Offset> points, double minimumSize) {
  if (points.length < 2) return null;
  final first = points.first, last = points.last;
  var bounds = Rect.fromPoints(first, first);
  var length = 0.0;
  for (var index = 1; index < points.length; index++) {
    final point = points[index];
    bounds = bounds.expandToInclude(Rect.fromPoints(point, point));
    length += (point - points[index - 1]).distance;
  }
  final span = math.max(bounds.width, bounds.height);
  if (span < minimumSize) return null;
  final closed = (last - first).distance <= span * .22;
  if (closed && bounds.shortestSide >= span * .25) {
    final tolerance = bounds.shortestSide * .12;
    final edges = [
      (bounds.topLeft, bounds.topRight),
      (bounds.topRight, bounds.bottomRight),
      (bounds.bottomRight, bounds.bottomLeft),
      (bounds.bottomLeft, bounds.topLeft),
    ];
    bool nearEdge(Offset point) => edges.any(
      (edge) => _segmentDistance(point, edge.$1, edge.$2) <= tolerance,
    );
    final corners = [for (final edge in edges) edge.$1];
    if (points.where(nearEdge).length >= points.length * .9 &&
        corners.every(
          (corner) => points.any(
            (point) => (corner - point).distance <= tolerance * 1.8,
          ),
        )) {
      return [...corners, corners.first];
    }
    final radius = (bounds.width + bounds.height) / 4;
    if (bounds.shortestSide >= span * .78 &&
        points
                .where(
                  (point) =>
                      ((point - bounds.center).distance - radius).abs() <=
                      radius * .21,
                )
                .length >=
            points.length * .9) {
      final angle = (first - bounds.center).direction;
      return [
        for (var step = 0; step <= 48; step++)
          bounds.center +
              Offset.fromDirection(angle + step * math.pi / 24, radius),
      ];
    }
  }

  final direction = last - first;
  if (direction.distance >= minimumSize &&
      length <= direction.distance * 1.2 &&
      points.every(
        (point) => _segmentDistance(point, first, last) <= span * .08,
      )) {
    const increment = math.pi / 12;
    final angle = (direction.direction / increment).round() * increment;
    return [first, first + Offset.fromDirection(angle, direction.distance)];
  }

  // A single-stroke arrow runs from tail to tip, back one side, then
  // back through the tip to the opposite side.
  if (!closed) {
    var tipIndex = 0;
    for (var index = 1; index < points.length; index++) {
      if ((points[index] - first).distanceSquared >
          (points[tipIndex] - first).distanceSquared) {
        tipIndex = index;
      }
    }
    if (tipIndex > 0 && tipIndex < points.length - 2) {
      final tip = points[tipIndex];
      final shaft = tip - first;
      final size = shaft.distance;
      if (size >= minimumSize &&
          points
              .take(tipIndex)
              .every(
                (point) => _segmentDistance(point, first, tip) <= size * .08,
              )) {
        final axis = shaft / size;
        double side(Offset p) =>
            (p.dx - tip.dx) * axis.dy - (p.dy - tip.dy) * axis.dx;
        double back(Offset p) =>
            (tip.dx - p.dx) * axis.dx + (tip.dy - p.dy) * axis.dy;
        final head = points
            .skip(tipIndex + 1)
            .where(
              (point) => back(point) >= size * .08 && back(point) <= size * .45,
            );
        if (head.any((p) => side(p) >= size * .06) &&
            head.any((p) => side(p) <= -size * .06)) {
          final normal = Offset(-axis.dy, axis.dx) * (size * .16);
          final base = tip - axis * (size * .23);
          return [first, tip, base + normal, tip, base - normal];
        }
      }
    }
  }
  return null;
}
