import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class QueueItemTile extends StatefulWidget {
  const QueueItemTile({
    super.key,
    required this.name,
    required this.isCurrent,
    required this.isUrl,
    required this.playLabel,
    required this.removeLabel,
    required this.colorScheme,
    required this.onActivate,
    required this.onRemove,
    this.isVideo = false,
    this.reorderLabel,
    this.reorderIndex,
    this.focusNode,
  });

  final String name;
  final bool isCurrent;
  final bool isUrl;
  final bool isVideo;
  final String playLabel;
  final String removeLabel;
  final String? reorderLabel;
  final int? reorderIndex;
  final ColorScheme colorScheme;
  final VoidCallback onActivate;
  final VoidCallback onRemove;
  final FocusNode? focusNode;

  @override
  State<QueueItemTile> createState() => _QueueItemTileState();
}

class _QueueItemTileState extends State<QueueItemTile> {
  final _ownNode = FocusNode();

  FocusNode get _node => widget.focusNode ?? _ownNode;

  @override
  void dispose() {
    _ownNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild on every focus change, including focus leaving the row.
    return ListenableBuilder(
      listenable: _node,
      builder: (context, _) => _buildRow(context),
    );
  }

  Widget _buildRow(BuildContext context) {
    final name = widget.name;
    final isCurrent = widget.isCurrent;
    final colorScheme = widget.colorScheme;
    final onActivate = widget.onActivate;
    final onRemove = widget.onRemove;
    final reorderLabel = widget.reorderLabel;
    final reorderIndex = widget.reorderIndex;
    final baseLabel = isCurrent ? '${widget.playLabel}: $name' : name;
    final label = reorderLabel == null
        ? baseLabel
        : '$baseLabel. $reorderLabel';
    return Semantics(
      label: label,
      selected: isCurrent,
      button: true,
      onTap: onActivate,
      onLongPress: onRemove,
      child: Focus(
        focusNode: _node,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) {
            return KeyEventResult.ignored;
          }
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.arrowDown) {
            FocusScope.of(context).nextFocus();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.arrowUp) {
            FocusScope.of(context).previousFocus();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.space) {
            onActivate();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.delete ||
              key == LogicalKeyboardKey.backspace) {
            onRemove();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Container(
            key: const ValueKey('queue-item-outline'),
            foregroundDecoration: _node.hasFocus
                ? BoxDecoration(
                    border: Border.all(color: colorScheme.primary, width: 2),
                    borderRadius: BorderRadius.circular(10),
                  )
                : null,
            child: Material(
              color: isCurrent
                  ? colorScheme.primaryContainer.withValues(alpha: 0.58)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                canRequestFocus: false,
                onTap: onActivate,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      ExcludeSemantics(
                        child: Icon(
                          isCurrent
                              ? Icons.play_arrow
                              : widget.isUrl
                              ? Icons.link
                              : widget.isVideo
                              ? Icons.movie
                              : Icons.music_note,
                          size: 18,
                          color: isCurrent
                              ? colorScheme.primary
                              : colorScheme.onSurface.withValues(alpha: 0.54),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          name,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: isCurrent
                                ? FontWeight.w600
                                : FontWeight.normal,
                            color: isCurrent
                                ? colorScheme.onPrimaryContainer
                                : colorScheme.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (reorderLabel != null)
                        ExcludeSemantics(
                          child: Tooltip(
                            message: reorderLabel,
                            child: reorderIndex == null
                                ? Icon(
                                    Icons.drag_handle,
                                    size: 18,
                                    color: colorScheme.onSurface.withValues(
                                      alpha: 0.40,
                                    ),
                                  )
                                : ReorderableDragStartListener(
                                    index: reorderIndex,
                                    child: Icon(
                                      Icons.drag_handle,
                                      size: 18,
                                      color: colorScheme.onSurface.withValues(
                                        alpha: 0.40,
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ExcludeFocus(
                        child: IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          tooltip: widget.removeLabel,
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: onRemove,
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
    );
  }
}
