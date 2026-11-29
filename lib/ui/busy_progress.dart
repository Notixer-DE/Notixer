import 'package:flutter/material.dart';

/// Keeps the content below a progress indicator in the same position.
class BusyProgress extends StatelessWidget {
  const BusyProgress({super.key, required this.busy});

  final bool busy;

  @override
  Widget build(BuildContext context) => busy
      ? const LinearProgressIndicator(minHeight: 4)
      : const SizedBox(height: 4);
}
