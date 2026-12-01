import 'package:flutter/gestures.dart';

/// Recognizes stationary, overlapping two- or three-finger taps. Navigation
/// continues to receive touch events and cancels this gesture as soon as a
/// finger moves far enough to pan or pinch.
class DrawingHistoryGesture {
  final _contacts = <int, Offset>{};
  Duration? _start;
  int _peak = 0;
  bool _canceled = false;

  int? observe(PointerEvent event, {required bool allowStart}) {
    if (event.kind != PointerDeviceKind.touch) return null;
    if (event is PointerDownEvent) {
      if (!allowStart) {
        if (_contacts.isNotEmpty) _canceled = true;
        return null;
      }
      _start ??= event.timeStamp;
      _contacts[event.pointer] = event.position;
      if (_contacts.length > _peak) _peak = _contacts.length;
      return null;
    }
    final start = _contacts[event.pointer];
    if (start == null) return null;
    if ((event.position - start).distance > 10) _canceled = true;
    if (event is! PointerUpEvent &&
        event is! PointerCancelEvent &&
        event is! PointerRemovedEvent) {
      return null;
    }
    _canceled |= event is! PointerUpEvent;
    _contacts.remove(event.pointer);
    if (_contacts.isNotEmpty) return null;
    final count =
        !_canceled &&
            event.timeStamp - _start! <= const Duration(milliseconds: 300) &&
            (_peak == 2 || _peak == 3)
        ? _peak
        : null;
    reset();
    return count;
  }

  void reset() {
    _contacts.clear();
    _start = null;
    _peak = 0;
    _canceled = false;
  }
}
