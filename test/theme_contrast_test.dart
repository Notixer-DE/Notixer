import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/ui/noter_theme.dart';

void main() {
  test('accent text and interactive controls meet WCAG AA contrast', () {
    double contrast(Color foreground, Color background) {
      final a = foreground.computeLuminance();
      final b = background.computeLuminance();
      return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
    }

    for (final surface in [Colors.white, NoterTheme.active]) {
      expect(contrast(NoterTheme.accent, surface), greaterThanOrEqualTo(4.5));
    }
    final thumb = NoterTheme.light.scrollbarTheme.thumbColor!;
    for (final surface in [
      Colors.white,
      NoterTheme.workspace,
      NoterTheme.active,
    ]) {
      expect(
        contrast(NoterTheme.controlBorder, surface),
        greaterThanOrEqualTo(3),
      );
      for (final state in [
        <WidgetState>{},
        {WidgetState.hovered},
      ]) {
        expect(
          contrast(thumb.resolve(state)!, surface),
          greaterThanOrEqualTo(3),
        );
      }
    }
  });
}
