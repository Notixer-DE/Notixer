import 'package:flutter/material.dart';
import 'noter_theme.dart';

/// The PDF and Markdown tool strips share sizing, borders and interaction
/// states. Desktop density never shrinks touch targets on a phone or tablet.
class WorkspaceToolbar extends StatelessWidget {
  const WorkspaceToolbar({
    super.key,
    required this.child,
    this.phoneOverlay = false,
    this.minHeight = 0,
  });
  final Widget child;
  static const double overlayHeight = 36;
  final bool phoneOverlay;
  final double minHeight;
  @override
  Widget build(BuildContext context) {
    final custom = Theme.of(context).listTileTheme.minTileHeight != null;
    final compact =
        NoterTheme.compactControlTargets(context) ||
        (custom && NoterTheme.controlExtent(context) < 48);
    final extent = phoneOverlay
        ? overlayHeight
        : NoterTheme.controlExtent(context);
    return Theme(
      data: Theme.of(context).copyWith(
        visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
        materialTapTargetSize: compact || phoneOverlay
            ? MaterialTapTargetSize.shrinkWrap
            : MaterialTapTargetSize.padded,
        iconButtonTheme: IconButtonThemeData(
          style: NoterTheme.selectableIconStyle(
            IconButton.styleFrom(
              minimumSize: Size.square(extent),
              maximumSize: Size.square(extent),
              padding: EdgeInsets.zero,
              iconSize: custom ? Theme.of(context).iconTheme.size : 18,
              hoverColor: Theme.of(context).colorScheme.surfaceContainerHighest,
              highlightColor: Theme.of(context).colorScheme.primaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(5),
              ),
            ),
            Theme.of(context).colorScheme.onSurfaceVariant,
            selectionColor: Theme.of(context).colorScheme.primaryContainer,
            selectedForeground: Theme.of(
              context,
            ).colorScheme.onPrimaryContainer,
          ),
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(
            bottom: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
        ),
        child: SizedBox(
          height: phoneOverlay
              ? overlayHeight
              : minHeight.clamp(
                  custom
                      ? extent
                      : compact
                      ? 44.0
                      : 52.0,
                  double.infinity,
                ),
          child: child,
        ),
      ),
    );
  }
}

class WorkspaceSidebar extends StatelessWidget {
  const WorkspaceSidebar({
    super.key,
    required this.child,
    this.trailing = false,
    this.showDivider = true,
  });
  final Widget child;
  final bool trailing, showDivider;
  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: !showDivider
          ? null
          : trailing
          ? BorderDirectional(
              start: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            )
          : BorderDirectional(
              end: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
    ),
    child: child,
  );
}

class ToolbarSeparator extends StatelessWidget {
  const ToolbarSeparator({super.key});
  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 6),
    child: Center(
      child: SizedBox(
        height: 18,
        child: VerticalDivider(width: 1, thickness: 1),
      ),
    ),
  );
}

class DocumentTypeBadge extends StatelessWidget {
  const DocumentTypeBadge(this.label, {super.key});
  final String label;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      borderRadius: BorderRadius.circular(3),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          height: 1.2,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );
}

/// Shares the tab restore action without remounting document editors.
class DocumentTabsChrome extends InheritedWidget {
  const DocumentTabsChrome({
    super.key,
    required this.onShowTabs,
    this.onSwipe,
    this.tabsVisible = false,
    required super.child,
  });
  final ValueChanged<int>? onSwipe;
  final VoidCallback? onShowTabs;
  final bool tabsVisible;
  static bool visible(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DocumentTabsChrome>()
          ?.tabsVisible ??
      false;
  static VoidCallback? action(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<DocumentTabsChrome>()
      ?.onShowTabs;
  static double? leadingWidth(BuildContext context) =>
      action(context) == null ? null : 96;
  @override
  bool updateShouldNotify(DocumentTabsChrome oldWidget) =>
      onSwipe != oldWidget.onSwipe ||
      onShowTabs != oldWidget.onShowTabs ||
      tabsVisible != oldWidget.tabsVisible;
}

class DocumentNavigation extends StatelessWidget {
  const DocumentNavigation({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final restore = DocumentTabsChrome.action(context);
    if (restore == null) return child;
    return Row(
      children: [
        IconButton(
          tooltip: 'Show document tabs',
          onPressed: restore,
          icon: const Icon(Icons.tab),
        ),
        Expanded(child: child),
      ],
    );
  }
}

/// Workspace navigation depends on available logical size, not the OS.
bool workspaceUsesRail(BuildContext context, double width, double height) =>
    width >= 600 &&
    height >= 480 &&
    (width >= 840 || width >= height) &&
    MediaQuery.textScalerOf(context).scale(14) <= 21;

/// Shared semantic accents for shortcuts, folders and document types.
class WorkspaceBadge extends StatelessWidget {
  const WorkspaceBadge(this.icon, this.index, {super.key, this.tint});
  final Color? tint;
  final IconData icon;
  final int index;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color =
        tint ??
        switch (index % 4) {
          1 =>
            colors.brightness == Brightness.dark
                ? const Color(0xff83dbc5)
                : const Color(0xff137563),
          2 =>
            colors.brightness == Brightness.dark
                ? const Color(0xffffb589)
                : const Color(0xffb35425),
          3 =>
            colors.brightness == Brightness.dark
                ? const Color(0xff91baff)
                : const Color(0xff365bb7),
          _ => colors.primary,
        };
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: color.withValues(alpha: .11),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, color: color, size: 19),
    );
  }
}
