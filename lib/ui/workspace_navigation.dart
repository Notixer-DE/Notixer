import 'package:flutter/material.dart';

import 'workspace_chrome.dart';

enum WorkspaceArea {
  today('Today', Icons.wb_sunny_outlined),
  files('Files', Icons.folder_outlined),
  tasks('Tasks', Icons.check_circle_outline),
  board('Board', Icons.view_kanban_outlined),
  study('Study', Icons.layers_outlined),
  journal('Journal', Icons.menu_book_outlined),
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
    required this.onCreate,
    required this.search,
    required this.syncStatus,
    this.shortcuts = const [],
    required this.selected,
    required this.onSelect,
    required this.child,
    this.back,
    this.actions = const [],
  });

  final VoidCallback onCreate;
  final Widget Function(bool expanded) search;
  final Widget Function(bool expanded) syncStatus;
  final List<Widget> shortcuts;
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
    builder: (context, box) {
      final rail = workspaceUsesRail(context, box.maxWidth, box.maxHeight);
      final expanded = rail && !(_collapsed ?? box.maxWidth < 1150);
      final colors = Theme.of(context).colorScheme;
      final destinations = [
        WorkspaceArea.today,
        WorkspaceArea.files,
        WorkspaceArea.tasks,
        if (rail) ...[WorkspaceArea.journal, WorkspaceArea.study],
        WorkspaceArea.more,
      ];
      final area = widget.selected;
      final group = area == WorkspaceArea.board
          ? WorkspaceArea.tasks
          : area.group;
      final selected = destinations.contains(group)
          ? group
          : WorkspaceArea.more;
      final header = Material(
        color: colors.surface,
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height:
                Theme.of(context).appBarTheme.toolbarHeight?.clamp(44, 56) ??
                54,
            child: Row(
              children: [
                if (widget.back != null)
                  BackButton(onPressed: widget.back)
                else
                  const SizedBox(width: 16),
                if (!rail && area == WorkspaceArea.today) ...[
                  _mark(context, 28),
                  const SizedBox(width: 9),
                ],
                if (expanded && area == WorkspaceArea.today)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: widget.search(true),
                    ),
                  )
                else
                  Expanded(
                    child: Text(
                      area == WorkspaceArea.today ? 'Notixer' : area.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ...widget.actions,
                if (!expanded || area != WorkspaceArea.today)
                  widget.search(false),
                if (!expanded) widget.syncStatus(false),
                if (rail) ...[
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Create',
                    child: FilledButton.icon(
                      onPressed: widget.onCreate,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('New'),
                    ),
                  ),
                ],
                const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      );
      return Column(
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (rail)
                  Material(
                    key: const ValueKey('workspace-rail'),
                    color: colors.surfaceContainerHighest,
                    child: SafeArea(
                      right: false,
                      child: SizedBox(
                        width: expanded ? 218 : 80,
                        child: Column(
                          children: [
                            SizedBox(
                              height: 64,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (expanded) ...[
                                    const SizedBox(width: 18),
                                    _mark(context, 32),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        'Notixer',
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleLarge,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                  IconButton(
                                    tooltip: expanded
                                        ? 'Collapse navigation'
                                        : 'Expand navigation',
                                    onPressed: () =>
                                        setState(() => _collapsed = expanded),
                                    icon: Icon(
                                      expanded ? Icons.menu_open : Icons.menu,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: ListView(
                                padding: EdgeInsets.symmetric(
                                  horizontal: expanded ? 12 : 6,
                                  vertical: 10,
                                ),
                                children: [
                                  for (final d in destinations)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 5),
                                      child: _item(
                                        context,
                                        d,
                                        selected,
                                        expanded: expanded,
                                        rail: true,
                                      ),
                                    ),
                                  if (expanded) ...widget.shortcuts,
                                ],
                              ),
                            ),
                            if (expanded && selected != WorkspaceArea.more)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  4,
                                  12,
                                  16,
                                ),
                                child: _item(
                                  context,
                                  WorkspaceArea.settings,
                                  area,
                                  expanded: true,
                                  rail: true,
                                ),
                              ),
                            if (expanded)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  0,
                                  12,
                                  12,
                                ),
                                child: widget.syncStatus(true),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  key: const ValueKey('workspace-content'),
                  child: Column(
                    children: [
                      header,
                      const Divider(height: 1),
                      Expanded(child: widget.child),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (!rail && MediaQuery.viewInsetsOf(context).bottom == 0)
            Material(
              color: colors.surface,
              shape: Border(top: BorderSide(color: colors.outlineVariant)),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      for (final d in destinations) ...[
                        if (d == WorkspaceArea.tasks)
                          Expanded(
                            child: Center(
                              child: IconButton.filled(
                                tooltip: 'Create',
                                onPressed: widget.onCreate,
                                style: IconButton.styleFrom(
                                  backgroundColor: colors.primary,
                                  foregroundColor: colors.onPrimary,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  fixedSize: const Size.square(48),
                                ),
                                icon: const Icon(Icons.add, size: 23),
                              ),
                            ),
                          ),
                        Expanded(child: _item(context, d, selected)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _mark(BuildContext context, double size) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.primary,
        borderRadius: BorderRadius.circular(size * .31),
      ),
      child: Text(
        'N',
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontFamily: 'Manrope',
          height: 1,
          fontSize: size * .68,
          fontWeight: FontWeight.w900,
          color: colors.onPrimary,
        ),
      ),
    );
  }

  Widget _item(
    BuildContext context,
    WorkspaceArea d,
    WorkspaceArea selected, {
    bool expanded = false,
    bool rail = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = d == selected;
    final color = active ? colors.primary : colors.onSurfaceVariant;
    return Tooltip(
      message: d.label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        selected: active,
        label: d.label,
        child: Material(
          color: active && rail ? colors.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('workspace-${d.name}'),
            onTap: () => widget.onSelect(d),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: expanded ? 12 : 1,
                  vertical: 5,
                ),
                child: LayoutBuilder(
                  builder: (context, box) {
                    final icon = Icon(
                      d.icon,
                      color: color,
                      size: expanded ? 20 : 22,
                    );
                    final label = ExcludeSemantics(
                      child: Text(
                        d.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            (expanded
                                    ? theme.textTheme.titleMedium
                                    : theme.textTheme.labelSmall)
                                ?.copyWith(
                                  color: color,
                                  fontWeight: active
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                      ),
                    );
                    if (expanded) {
                      return Row(
                        children: [
                          icon,
                          const SizedBox(width: 12),
                          Expanded(child: label),
                        ],
                      );
                    }
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        icon,
                        if (MediaQuery.textScalerOf(context).scale(11) * 4.5 <=
                            box.maxWidth) ...[
                          const SizedBox(height: 4),
                          label,
                        ],
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
