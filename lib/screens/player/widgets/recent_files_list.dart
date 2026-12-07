import 'package:flutter/material.dart';

import '../../../playback/recent_entry_presentation.dart';
import '../../../theme/emphasis_colors.dart';
import '../../../widgets/recent_entry_icon.dart';

class RecentFilesList extends StatelessWidget {
  const RecentFilesList({
    super.key,
    required this.recents,
    this.onOpen,
    this.dense = false,
  });

  final List<String> recents;
  final ValueChanged<String>? onOpen;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: colorScheme.subtleFill,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < recents.length; i++)
                _RecentRow(
                  index: i,
                  entry: RecentEntryPresentation.fromStored(recents[i]),
                  onOpen: onOpen,
                  dense: dense,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({
    required this.index,
    required this.entry,
    required this.onOpen,
    required this.dense,
  });

  final int index;
  final RecentEntryPresentation entry;
  final ValueChanged<String>? onOpen;
  final bool dense;

  static const _showLocationMinWidth = 280.0;
  static const _locationMaxWidth = 120.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final enabled = onOpen != null;
    void open() => onOpen?.call(entry.stored);
    final icon = recentEntryIcon(entry.kind);
    final rowHeight = dense ? 32.0 : 36.0;
    final tileSize = dense ? 24.0 : 28.0;
    final tileRadius = dense ? 7.0 : 8.0;
    final iconSize = dense ? 14.0 : 16.0;

    return Tooltip(
      key: Key('empty-recent-$index'),
      message: entry.stored,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: entry.title,
        onTap: enabled ? open : null,
        child: ExcludeSemantics(
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            canRequestFocus: enabled,
            onTap: enabled ? open : null,
            child: SizedBox(
              height: rowHeight,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final showLocation =
                      entry.location.isNotEmpty &&
                      constraints.maxWidth >= _showLocationMinWidth;
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: [
                        Container(
                          width: tileSize,
                          height: tileSize,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: colorScheme.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(tileRadius),
                          ),
                          child: Icon(
                            icon,
                            size: iconSize,
                            color: colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            entry.title,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.textStrong,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (showLocation) ...[
                          const SizedBox(width: 12),
                          ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: _locationMaxWidth,
                            ),
                            child: Text(
                              entry.location,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.textMuted,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
