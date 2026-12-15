import 'package:flutter/material.dart';

/// Local decorative artwork. The same file has a stable cover on every device.
class LandscapeCover extends StatelessWidget {
  const LandscapeCover(this.id, {super.key, this.child, this.variant});
  final String id;
  final Widget? child;
  final int? variant;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const names = ['purple', 'teal', 'blue', 'peach'];
    final index =
        variant ??
        id.codeUnits.fold<int>(0, (h, c) => (h * 31 + c) % names.length);
    final dark = colors.brightness == Brightness.dark;
    final tint = dark ? const Color(0xff211e36) : const Color(0xfff0ecff);
    return ClipRRect(
      borderRadius: BorderRadius.circular(child == null ? 9 : 20),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          Positioned.fill(
            child: Image.asset(
              'assets/landscapes/${names[index]}.png',
              excludeFromSemantics: true,
              fit: BoxFit.cover,
              alignment: Alignment.centerRight,
              errorBuilder: (_, _, _) =>
                  ColoredBox(color: colors.primaryContainer),
            ),
          ),
          if (child != null)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    tint,
                    tint.withValues(alpha: .95),
                    tint.withValues(alpha: 0),
                  ],
                  stops: const [0, .45, 1],
                ),
              ),
              child: child,
            )
          else
            const SizedBox.expand(),
        ],
      ),
    );
  }
}
