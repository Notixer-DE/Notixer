import 'package:flutter/material.dart';

import 'workspace_chrome.dart';

enum WorkspaceArea {
  today('Today', Icons.wb_sunny_outlined),
  files('Files', Icons.folder_outlined),
  tasks('Tasks', Icons.checklist),
  board('Board', Icons.view_kanban_outlined),
  study('Study', Icons.school_outlined),
  journal('Journal', Icons.event_note_outlined),
  more('More', Icons.more_horiz),
  search('Search', Icons.search),
  inbox('Inbox', Icons.inbox_outlined),
  tags('Tags', Icons.sell_outlined),
  views('Views', Icons.bookmarks_outlined),
  templates('Templates', Icons.dashboard_customize_outlined),
  backups('Backups', Icons.backup_outlined),
  settings('Settings', Icons.settings_outlined);

  const WorkspaceArea(this.label, this.icon);
  final String label;
  final IconData icon;

  WorkspaceArea get group => switch (this) {
    inbox || tags => files,
    templates || backups || settings => more,
    _ => this,
  };
}

class WorkspaceNavigation extends StatefulWidget {
  const WorkspaceNavigation({
    super.key,
    required this.destinations,
    required this.selected,
    required this.onSelect,
    required this.child,
    this.back,
    this.actions = const [],
  });

  final List<WorkspaceArea> destinations;
  final WorkspaceArea selected;
  final ValueChanged<WorkspaceArea> onSelect;
  final VoidCallback? back;
  final List<Widget> actions;
  final Widget child;

  @override
  State<WorkspaceNavigation> createState() => _WorkspaceNavigationState();
}

class _WorkspaceNavigationState extends State<WorkspaceNavigation> {
  bool? _collapsed;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final rail = workspaceUsesRail(
        context,
        constraints.maxWidth,
        constraints.maxHeight,
      );
      final canExtend = rail && constraints.maxWidth >= 800;
      final extended =
          canExtend && !(_collapsed ?? constraints.maxWidth < 1200);
      final destinations = widget.destinations;
      final selected = widget.selected;
      final back = widget.back;
      final index = destinations.indexOf(selected.group);
      final bottomBar = !rail && MediaQuery.viewInsetsOf(context).bottom == 0;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return Column(
        children: [
          Material(
            color: colors.surface,
            child: SafeArea(
              bottom: false,
              child: SizedBox(
                height: theme.listTileTheme.minTileHeight == null
                    ? 52
                    : (theme.appBarTheme.toolbarHeight ?? 48).clamp(32, 56),
                child: Row(
                  children: [
                    if (back != null) BackButton(onPressed: back),
                    if (canExtend)
                      IconButton(
                        tooltip: extended
                            ? 'Collapse navigation'
                            : 'Expand navigation',
                        icon: Icon(extended ? Icons.menu_open : Icons.menu),
                        onPressed: () => setState(() => _collapsed = extended),
                      )
                    else if (back == null)
                      const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        selected == WorkspaceArea.today
                            ? 'Notixer'
                            : selected.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    ...widget.actions,
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (rail)
                  WorkspaceSidebar(
                    child: NavigationRail(
                      key: const ValueKey('workspace-rail'),
                      backgroundColor: colors.surface,
                      useIndicator: true,
                      indicatorColor: colors.primaryContainer,
                      selectedLabelTextStyle: theme.textTheme.labelLarge
                          ?.copyWith(color: colors.onPrimaryContainer),
                      scrollable: true,
                      extended: extended,
                      labelType: extended
                          ? NavigationRailLabelType.none
                          : NavigationRailLabelType.all,
                      selectedIndex: index < 0 ? null : index,
                      onDestinationSelected: (index) =>
                          widget.onSelect(destinations[index]),
                      minExtendedWidth: 176,
                      destinations: [
                        for (final destination in destinations)
                          NavigationRailDestination(
                            icon: Icon(
                              destination.icon,
                              key: ValueKey('workspace-${destination.name}'),
                            ),
                            label: Text(destination.label),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  key: const ValueKey('workspace-content'),
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    removeBottom: bottomBar,
                    child: widget.child,
                  ),
                ),
              ],
            ),
          ),
          if (bottomBar && destinations.isNotEmpty)
            SizedBox(
              width: double.infinity,
              child: _WorkspaceBottomBar(
                destinations: destinations,
                selected: selected.group,
                onSelect: widget.onSelect,
              ),
            ),
        ],
      );
    },
  );
}

class _WorkspaceBottomBar extends StatelessWidget {
  const _WorkspaceBottomBar({
    required this.destinations,
    required this.selected,
    required this.onSelect,
  });

  final List<WorkspaceArea> destinations;
  final WorkspaceArea selected;
  final ValueChanged<WorkspaceArea> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = theme.textTheme.labelSmall!;
    return Material(
      color: colors.surface,
      shape: Border(top: BorderSide(color: colors.outlineVariant)),
      child: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final count = destinations.length;
            final capacity = (constraints.maxWidth / 48).floor().clamp(
              1,
              count,
            );
            final rows = (count / capacity).ceil();
            final columns = (count / rows).ceil();
            final width = (constraints.maxWidth / columns).floorToDouble();
            final text = TextPainter(
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            );
            final showLabels = destinations.every((destination) {
              text.text = TextSpan(text: destination.label, style: label);
              text.layout();
              return text.width + 8 <= width;
            });
            text.dispose();
            return Wrap(
              alignment: WrapAlignment.center,
              children: [
                for (final destination in destinations)
                  SizedBox(
                    width: width,
                    child: Semantics(
                      label: destination.label,
                      selected: destination == selected,
                      button: true,
                      child: Tooltip(
                        message: destination.label,
                        excludeFromSemantics: true,
                        child: InkWell(
                          key: ValueKey('workspace-${destination.name}'),
                          onTap: () => onSelect(destination),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Container(
                                    width: 40,
                                    height: 28,
                                    decoration: ShapeDecoration(
                                      shape: const StadiumBorder(),
                                      color: destination == selected
                                          ? colors.primaryContainer
                                          : Colors.transparent,
                                    ),
                                    child: Icon(
                                      destination.icon,
                                      color: destination == selected
                                          ? colors.onPrimaryContainer
                                          : colors.onSurfaceVariant,
                                    ),
                                  ),
                                  if (showLabels)
                                    ExcludeSemantics(
                                      child: Text(
                                        destination.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: label.copyWith(
                                          color: destination == selected
                                              ? colors.onPrimaryContainer
                                              : colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
