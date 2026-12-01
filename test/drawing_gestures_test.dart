import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/ink.dart';
import 'package:noter/editor/ink_shape.dart';
import 'package:noter/input/drawing_history_gesture.dart';
import 'package:noter/ui/ink_layer.dart';

void main() {
  test('fits a line to the nearest 15 degrees', () {
    final points = [Offset.zero, const Offset(20, 6), const Offset(40, 10)];
    final shape = snapInkShape(points, 24)!;
    expect(shape, hasLength(2));
    expect((shape.last - shape.first).direction, closeTo(math.pi / 12, 1e-8));
    expect(snapInkShape(points, 60), isNull);
  });

  test('distinguishes a rectangle, circle and arrow', () {
    const rectangle = [
      Offset.zero,
      Offset(84, 0),
      Offset(84, 46),
      Offset(0, 46),
      Offset.zero,
    ];
    expect(snapInkShape(rectangle, 24), rectangle);
    final circle = [
      for (var index = 0; index <= 24; index++)
        Offset.fromDirection(index * math.pi / 12, 35),
    ];
    final fittedCircle = snapInkShape(circle, 24)!;
    expect(fittedCircle, hasLength(49));
    expect(
      fittedCircle.every((point) => (point.distance - 35).abs() < .001),
      isTrue,
    );
    const arrow = [
      Offset.zero,
      Offset(40, 0),
      Offset(80, 0),
      Offset(62, -13),
      Offset(80, 0),
      Offset(62, 13),
    ];
    final fittedArrow = snapInkShape(arrow, 24)!;
    expect(fittedArrow, hasLength(5));
    expect(fittedArrow[1], fittedArrow[3]);
  });

  testWidgets('a hold replaces the preview and commits one undoable ink edit', (
    tester,
  ) async {
    final controller = InkController(InkDocument(generation: 'shapes'));
    final live = LiveInk(controller);
    addTearDown(() {
      live.dispose();
      controller.dispose();
    });
    final edits = <InkEdit>[];
    controller.onEdit = edits.add;
    live.begin('1:0', 0xff293139, 2, shapeMinimum: 24);
    live.add(0, 0, .5);
    live.add(20, 6, .5);
    live.add(40, 10, .5);
    expect(live.tail!.pointCount, 3);
    await tester.pump(const Duration(milliseconds: 450));
    expect(live.tail!.pointCount, 2);
    expect(controller.index.strokes, isEmpty);
    live.finish();
    expect(controller.index.strokes.single.pointCount, 2);
    expect(edits, hasLength(1));
    expect(edits.single.add, hasLength(1));
  });

  test('recognizes simultaneous tap counts and ignores a pinch', () {
    final gesture = DrawingHistoryGesture();
    int? observe(PointerEvent e) => gesture.observe(e, allowStart: true);
    for (final taps in [2, 3]) {
      for (var i = 1; i <= taps; i++) {
        expect(
          observe(PointerDownEvent(pointer: i, position: Offset(i * 15, 20))),
          isNull,
        );
      }
      for (var i = 1; i <= taps; i++) {
        final result = observe(
          PointerUpEvent(pointer: i, position: Offset(i * 15, 20)),
        );
        expect(result, i == taps ? taps : isNull);
      }
    }
    observe(const PointerDownEvent(pointer: 1, position: Offset(20, 20)));
    observe(const PointerDownEvent(pointer: 2, position: Offset(50, 20)));
    observe(const PointerMoveEvent(pointer: 2, position: Offset(80, 20)));
    expect(
      observe(const PointerUpEvent(pointer: 1, position: Offset(20, 20))),
      isNull,
    );
    expect(
      observe(const PointerUpEvent(pointer: 2, position: Offset(80, 20))),
      isNull,
    );
  });
}
