import 'dart:async';

import 'package:flutter/material.dart';

import '../../../models/playable_source.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/playlist_service.dart';
import '../../../playback/player_path_utils.dart';
import '../../../theme/emphasis_colors.dart';
import '../../../theme/glass_decorations.dart';
import '../../../widgets/queue_item_tile.dart';

const _listPadding = 8.0;

Future<bool?> showClearQueueConfirmation(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) {
      final dialogL10n = AppLocalizations.of(ctx);
      return AlertDialog(
        title: Text(dialogL10n.dialogClearQueueTitle),
        content: Text(dialogL10n.dialogClearQueueBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(dialogL10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(dialogL10n.actionClear),
          ),
        ],
      );
    },
  );
}

class PlayQueueDrawer extends StatefulWidget {
  const PlayQueueDrawer({
    super.key,
    required this.playlist,
    required this.hasCurrentFile,
    required this.onShowMediaInfo,
    required this.onSetShuffle,
    required this.onClearQueue,
    required this.onActivateItem,
    required this.onRemoveItem,
    required this.onAddFiles,
    required this.onAddFolder,
    required this.onOpenPlaylist,
    required this.onSavePlaylist,
    required this.onRemoveMissing,
  });

  final PlaylistService playlist;
  final bool Function() hasCurrentFile;
  final VoidCallback onShowMediaInfo;
  final ValueChanged<bool> onSetShuffle;
  final VoidCallback onClearQueue;
  final Future<bool> Function(PlayableSource) onActivateItem;
  final ValueChanged<int> onRemoveItem;
  final VoidCallback onAddFiles;
  final ValueChanged<bool> onAddFolder;
  final ValueChanged<bool> onOpenPlaylist;
  final VoidCallback onSavePlaylist;
  final VoidCallback onRemoveMissing;

  @override
  State<PlayQueueDrawer> createState() => _PlayQueueDrawerState();
}

class _PlayQueueDrawerState extends State<PlayQueueDrawer> {
  final _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    // Reveal once on open; later queue changes keep the scroll position.
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealCurrent());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  double _rowExtent(BuildContext context) =>
      52 * MediaQuery.textScalerOf(context).scale(13) / 13;

  void _revealCurrent() {
    if (!mounted || !_scrollController.hasClients) return;
    final playlist = widget.playlist;
    final index = playlist.index;
    if (index < 0 || index >= playlist.length) return;
    final position = _scrollController.position;
    final extent = _rowExtent(context);
    final target =
        _listPadding +
        index * extent +
        extent / 2 -
        position.viewportDimension / 2;
    _scrollController.jumpTo(target.clamp(0.0, position.maxScrollExtent));
  }

  /// Moves the highlight now and puts it back when the load fails.
  Future<void> _activateItem(int index, PlayableSource source) async {
    final playlist = widget.playlist;
    final snapshot = playlist.capture();
    playlist.jumpTo(index);
    // jumpTo notifies once, so read the revision after it, not before.
    final revision = playlist.revision;
    final loaded = await widget.onActivateItem(source);
    if (loaded || playlist.revision != revision) return;
    playlist.restore(snapshot);
  }

  @override
  Widget build(BuildContext context) {
    final playlist = widget.playlist;
    final hasCurrentFile = widget.hasCurrentFile;
    final onShowMediaInfo = widget.onShowMediaInfo;
    final onSetShuffle = widget.onSetShuffle;
    final onClearQueue = widget.onClearQueue;
    final onRemoveItem = widget.onRemoveItem;
    final onAddFiles = widget.onAddFiles;
    final onAddFolder = widget.onAddFolder;
    final onOpenPlaylist = widget.onOpenPlaylist;
    final onSavePlaylist = widget.onSavePlaylist;
    final onRemoveMissing = widget.onRemoveMissing;
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);

    return Drawer(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: FocusScope(
        child: GlassDrawerBody(
          child: SafeArea(
            child: ListenableBuilder(
              listenable: playlist,
              builder: (context, _) {
                final items = playlist.items;
                return Column(
                  children: [
                    // Header
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
                      child: Row(
                        children: [
                          Icon(Icons.queue_music, color: colorScheme.primary),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  l10n.dialogPlayQueueTitle,
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.bold),
                                ),
                                if (items.isNotEmpty)
                                  Text(
                                    l10n.queueItemCount(items.length),
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: colorScheme.textMuted,
                                        ),
                                  ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.info_outline),
                            tooltip: l10n.tooltipMediaInfo,
                            onPressed: !hasCurrentFile()
                                ? null
                                : onShowMediaInfo,
                          ),
                          if (items.isNotEmpty)
                            IconButton(
                              icon: Icon(
                                playlist.shuffle
                                    ? Icons.shuffle_on
                                    : Icons.shuffle,
                              ),
                              tooltip: l10n.tooltipShuffle,
                              onPressed: () {
                                onSetShuffle(!playlist.shuffle);
                              },
                            ),
                          if (items.isNotEmpty)
                            IconButton(
                              icon: const Icon(Icons.clear_all),
                              tooltip: l10n.actionClear,
                              onPressed: onClearQueue,
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    // List
                    Expanded(
                      child: items.isEmpty
                          ? Center(
                              child: Text(
                                l10n.dialogPlayQueueEmpty,
                                style: TextStyle(color: colorScheme.textMuted),
                              ),
                            )
                          : Semantics(
                              label: l10n.queueReorderSemantic,
                              child: ReorderableListView.builder(
                                scrollController: _scrollController,
                                itemExtent: _rowExtent(context),
                                buildDefaultDragHandles: false,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                itemCount: items.length,
                                onReorderItem: playlist.moveItem,
                                itemBuilder: (context, index) {
                                  final isCurrent = index == playlist.index;
                                  final source = items[index];
                                  final name = source.queueLabel;

                                  return QueueItemTile(
                                    key: ValueKey(
                                      'queue-$index-${source.value}',
                                    ),
                                    name: name,
                                    isCurrent: isCurrent,
                                    isUrl: source.isUrl,
                                    isVideo:
                                        source.isFile &&
                                        PlayerPathUtils.isVideoExtension(
                                          source.extension ?? '',
                                        ),
                                    playLabel: l10n.actionPlay,
                                    removeLabel: l10n.actionRemove,
                                    reorderLabel: l10n.queueReorderSemantic,
                                    reorderIndex: index,
                                    colorScheme: colorScheme,
                                    onActivate: () =>
                                        unawaited(_activateItem(index, source)),
                                    onRemove: () {
                                      onRemoveItem(index);
                                    },
                                  );
                                },
                              ),
                            ),
                    ),
                    const Divider(height: 1),
                    // Actions at bottom
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FilledButton.tonalIcon(
                                key: const Key('queue-add-files-button'),
                                onPressed: onAddFiles,
                                icon: const Icon(Icons.add),
                                label: Text(
                                  l10n.dialogPlayQueueAddFiles,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          _FooterIconButton(
                            key: const Key('queue-add-folder-button'),
                            tooltip: l10n.buttonOpenFolder,
                            icon: Icons.folder_open,
                            onPressed: () => onAddFolder(playlist.isEmpty),
                          ),
                          _FooterIconButton(
                            key: const Key('queue-open-playlist-button'),
                            tooltip: l10n.buttonOpenPlaylist,
                            icon: Icons.queue_music,
                            onPressed: () => onOpenPlaylist(playlist.isEmpty),
                          ),
                          if (items.isNotEmpty)
                            _FooterIconButton(
                              key: const Key('queue-save-playlist-button'),
                              tooltip: l10n.buttonSavePlaylist,
                              icon: Icons.save_alt,
                              onPressed: onSavePlaylist,
                            ),
                          if (items.isNotEmpty)
                            _FooterIconButton(
                              key: const Key('queue-remove-missing-button'),
                              tooltip: l10n.actionRemoveMissing,
                              icon: Icons.cleaning_services,
                              onPressed: onRemoveMissing,
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _FooterIconButton extends StatelessWidget {
  const _FooterIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      iconSize: 20,
      tooltip: tooltip,
      icon: Icon(icon),
      onPressed: onPressed,
    );
  }
}
