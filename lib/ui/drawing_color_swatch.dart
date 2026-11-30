import 'package:flutter/material.dart';

class DrawingColorSwatch extends StatelessWidget {
  const DrawingColorSwatch(this.color, {super.key, required this.selected});

  final Color color;
  final bool selected;

  @override
  Widget build(BuildContext context) => Container(
    width: 24,
    height: 24,
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: selected
          ? Border.all(
              color: Theme.of(context).colorScheme.onPrimaryContainer,
              width: 2,
            )
          : null,
    ),
    child: DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: Theme.of(context).colorScheme.onSurface),
      ),
    ),
  );
}
