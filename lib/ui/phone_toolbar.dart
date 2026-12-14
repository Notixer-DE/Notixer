import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../data/display_preferences.dart';

class PhoneButton extends StatelessWidget {
  const PhoneButton(
    this.label,
    this.icon,
    this.action, {
    super.key,
    this.selected = false,
    this.hold,
    this.color,
    this.swatch = false,
  });
  final String label;
  final IconData icon;
  final VoidCallback? action, hold;
  final bool selected, swatch;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final size = IconTheme.of(context).size!;
    final radius = BorderRadius.circular(3);
    return Tooltip(
      message: label,
      triggerMode: hold == null
          ? TooltipTriggerMode.longPress
          : TooltipTriggerMode.manual,
      child: Semantics(
        button: true,
        enabled: action != null,
        selected: selected,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: selected ? colors.primaryContainer : null,
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: action,
            onLongPress: action == null ? null : hold,
            child: SizedBox(
              width: size * 2,
              child: Center(
                child: swatch
                    ? Container(
                        width: size,
                        height: size,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: color,
                          border: Border.all(
                            color: colors.onSurface.withValues(alpha: .28),
                          ),
                        ),
                        child: selected
                            ? Icon(
                                Icons.check,
                                size: size - 2,
                                color:
                                    ThemeData.estimateBrightnessForColor(
                                          color!,
                                        ) ==
                                        Brightness.dark
                                    ? Colors.white
                                    : Colors.black,
                              )
                            : null,
                      )
                    : Icon(
                        icon,
                        size: size,
                        color: action == null
                            ? Theme.of(context).disabledColor
                            : color ??
                                  (selected
                                      ? colors.onPrimaryContainer
                                      : colors.onSurfaceVariant),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PhoneScroll extends StatelessWidget {
  const PhoneScroll({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => ScrollConfiguration(
    behavior: ScrollConfiguration.of(context).copyWith(
      scrollbars: false,
      dragDevices: PointerDeviceKind.values.toSet(),
    ),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

class PhoneToolbar extends StatelessWidget {
  const PhoneToolbar({
    super.key,
    required this.density,
    required this.children,
    required this.menu,
  });
  final PdfDensity density;
  final List<Widget> children;
  final Widget menu;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      child: SizedBox(
        key: const ValueKey('phone-pdf-bar'),
        height: density.height,
        child: IconTheme.merge(
          data: IconThemeData(size: density.icon),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Expanded(child: PhoneScroll(children: children)),
                SizedBox(width: density.icon * 2, child: menu),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PhoneDivider extends StatelessWidget {
  const PhoneDivider({super.key});
  @override
  Widget build(BuildContext context) => VerticalDivider(
    width: 1,
    thickness: 1,
    color: Theme.of(context).colorScheme.outlineVariant,
  );
}
