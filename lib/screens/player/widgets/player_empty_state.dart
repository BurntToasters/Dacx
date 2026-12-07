import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../playback/linux_install_kind.dart';
import '../../../theme/emphasis_colors.dart';
import 'player_center_panel.dart';
import 'recent_files_list.dart';

const _maxRecentRows = 5;

class PlayerEmptyState extends StatelessWidget {
  const PlayerEmptyState({
    super.key,
    required this.tipDismissed,
    required this.onDismissTip,
    required this.onOpenFile,
    required this.onOpenFolder,
    required this.onOpenPlaylist,
    required this.onOpenUrl,
    required this.onReopenLast,
    this.recentFiles = const [],
    this.onOpenRecent,
  });

  final bool tipDismissed;
  final VoidCallback onDismissTip;
  final VoidCallback onOpenFile;
  final VoidCallback onOpenFolder;
  final VoidCallback onOpenPlaylist;
  final VoidCallback onOpenUrl;
  final VoidCallback onReopenLast;
  final List<String> recentFiles;
  final ValueChanged<String>? onOpenRecent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final flatpak = LinuxInstallDetector.isFlatpak;
    final recents = recentFiles.take(_maxRecentRows).toList();
    final hasRecents = recents.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 520;
        final heroDiameter = hasRecents
            ? (compact ? 56.0 : 96.0)
            : (compact ? 72.0 : 132.0);
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: PlayerCenterPanel(
                maxWidth: 480,
                outerPadding: EdgeInsets.symmetric(
                  horizontal: compact ? 16 : 24,
                  vertical: compact ? (hasRecents ? 8 : 12) : 24,
                ),
                panelPadding: compact
                    ? const EdgeInsets.fromLTRB(24, 20, 24, 20)
                    : const EdgeInsets.fromLTRB(32, 34, 32, 38),
                children: [
                  PlayerCenterIconSurface(
                    icon: Icons.music_note,
                    size: 40,
                    diameter: heroDiameter,
                    color: colorScheme.primary.withValues(alpha: 0.88),
                  ),
                  SizedBox(height: compact ? 12 : 20),
                  Text(
                    flatpak
                        ? l10n.emptyStateFlatpakMessage
                        : l10n.emptyStateMessage,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colorScheme.textMedium,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  SizedBox(height: compact ? 16 : 24),
                  FilledButton.icon(
                    key: const Key('open-file-empty-button'),
                    onPressed: onOpenFile,
                    icon: const Icon(Icons.file_open_outlined),
                    label: Text(l10n.buttonOpenFile),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    alignment: WrapAlignment.center,
                    children: [
                      TextButton.icon(
                        key: const Key('open-folder-empty-button'),
                        onPressed: onOpenFolder,
                        icon: const Icon(Icons.folder_open),
                        label: Text(l10n.buttonOpenFolder),
                      ),
                      TextButton.icon(
                        key: const Key('open-playlist-empty-button'),
                        onPressed: onOpenPlaylist,
                        icon: const Icon(Icons.queue_music),
                        label: Text(l10n.buttonOpenPlaylist),
                      ),
                      TextButton.icon(
                        key: const Key('open-url-empty-button'),
                        onPressed: onOpenUrl,
                        icon: const Icon(Icons.link),
                        label: Text(l10n.buttonOpenUrl),
                      ),
                    ],
                  ),
                  if (hasRecents) ...[
                    SizedBox(height: compact ? 12 : 20),
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            l10n.emptyStateRecentTitle,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.textMuted,
                            ),
                          ),
                          TextButton.icon(
                            key: const Key('reopen-last-empty-button'),
                            onPressed: onReopenLast,
                            icon: const Icon(Icons.history, size: 16),
                            label: Text(l10n.buttonReopenLast),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    RecentFilesList(
                      recents: recents,
                      onOpen: onOpenRecent,
                      dense: compact,
                    ),
                  ],
                  if (!tipDismissed) ...[
                    SizedBox(height: compact ? 12 : 20),
                    Text(
                      l10n.emptyStateTipReopenLast,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.textMuted,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    TextButton(
                      key: const Key('empty-state-tip-dismiss'),
                      onPressed: onDismissTip,
                      child: Text(l10n.actionDismissTip),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
