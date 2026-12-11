import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../playback/linux_install_kind.dart';
import '../../../theme/emphasis_colors.dart';
import 'player_center_panel.dart';
import 'recent_files_list.dart';

const _maxRecentRows = 5;
const _maxCompactRecentRows = 3;

class PlayerEmptyState extends StatefulWidget {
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
    this.reopenLastShortcut,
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

  /// Active Reopen Last shortcut text, or null when it is unbound.
  final String? reopenLastShortcut;

  @override
  State<PlayerEmptyState> createState() => _PlayerEmptyStateState();
}

class _PlayerEmptyStateState extends State<PlayerEmptyState> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final flatpak = LinuxInstallDetector.isFlatpak;
    final shortcut = widget.reopenLastShortcut;
    final tipText = shortcut == null
        ? l10n.emptyStateTipReopenLastNoShortcut
        : l10n.emptyStateTipReopenLastWithShortcut(shortcut);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 520;
        final recents = widget.recentFiles
            .take(compact ? _maxCompactRecentRows : _maxRecentRows)
            .toList();
        final hasRecents = recents.isNotEmpty;
        final heroDiameter = hasRecents
            ? (compact ? 56.0 : 96.0)
            : (compact ? 72.0 : 132.0);
        // Outside the compact layout the tip is pinned below the scroll area,
        // so Dismiss stays reachable even when the recents overflow.
        final pinTip = !compact;
        final tipRow = widget.tipDismissed
            ? null
            : _buildTipRow(l10n, theme, colorScheme, tipText);
        return Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, viewport) => Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: viewport.maxHeight,
                      ),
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
                              color: colorScheme.primary.withValues(
                                alpha: 0.88,
                              ),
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
                              onPressed: widget.onOpenFile,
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
                                  onPressed: widget.onOpenFolder,
                                  icon: const Icon(Icons.folder_open),
                                  label: Text(l10n.buttonOpenFolder),
                                ),
                                TextButton.icon(
                                  key: const Key('open-playlist-empty-button'),
                                  onPressed: widget.onOpenPlaylist,
                                  icon: const Icon(Icons.queue_music),
                                  label: Text(l10n.buttonOpenPlaylist),
                                ),
                                TextButton.icon(
                                  key: const Key('open-url-empty-button'),
                                  onPressed: widget.onOpenUrl,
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
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: colorScheme.textMuted,
                                          ),
                                    ),
                                    TextButton.icon(
                                      key: const Key(
                                        'reopen-last-empty-button',
                                      ),
                                      onPressed: widget.onReopenLast,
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
                                onOpen: widget.onOpenRecent,
                                dense: compact,
                              ),
                            ],
                            if (!pinTip && tipRow != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: tipRow,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (pinTip && tipRow != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: tipRow,
              ),
          ],
        );
      },
    );
  }

  Widget _buildTipRow(
    AppLocalizations l10n,
    ThemeData theme,
    ColorScheme colorScheme,
    String tipText,
  ) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Row(
          children: [
            Expanded(
              child: Text(
                tipText,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.textMuted,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            TextButton(
              key: const Key('empty-state-tip-dismiss'),
              onPressed: widget.onDismissTip,
              child: Text(l10n.actionDismissTip),
            ),
          ],
        ),
      ),
    );
  }
}
