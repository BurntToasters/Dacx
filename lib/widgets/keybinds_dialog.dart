import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../services/player_shortcuts_service.dart';
import '../services/settings_service.dart';
import 'dialog_sizing.dart';

Future<void> showKeybindsDialog({
  required BuildContext context,
  required SettingsService settings,
}) async {
  final current = Map<String, List<String>>.from(settings.keybinds);
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setLocal) {
          final l10n = AppLocalizations.of(ctx);
          // Short windows: tighter chrome so two rows fit the list.
          final compact = MediaQuery.sizeOf(ctx).height < 420;
          return AlertDialog(
            insetPadding: EdgeInsets.symmetric(
              horizontal: 40,
              vertical: compact ? 12 : 24,
            ),
            titlePadding: compact
                ? const EdgeInsets.fromLTRB(16, 12, 16, 0)
                : null,
            contentPadding: compact
                ? const EdgeInsets.fromLTRB(12, 8, 12, 8)
                : null,
            actionsPadding: compact
                ? const EdgeInsets.fromLTRB(8, 0, 8, 4)
                : null,
            titleTextStyle: compact
                ? Theme.of(ctx).textTheme.titleMedium
                : null,
            title: Text(l10n.dialogKeyboardShortcutsTitle),
            content: SizedBox(
              width: dialogWidth(ctx, 460),
              height: dialogHeight(ctx, 480),
              child: Scrollbar(
                child: ListView(
                  children: [
                    if (!compact)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                        child: Text(
                          AppLocalizations.of(ctx).keybindsTip,
                          style: Theme.of(ctx).textTheme.bodySmall,
                        ),
                      ),
                    ...PlayerShortcutAction.values
                        .where(
                          (a) =>
                              settings.advancedPlaybackToolsEnabled ||
                              !PlayerShortcutsService.isAdvancedAction(a),
                        )
                        .map((a) {
                          final accels =
                              current[a.name] ??
                              defaultKeybinds[a]?.toList(growable: true) ??
                              const <String>[];
                          return ListTile(
                            dense: true,
                            title: Text(
                              shortcutActionLabel(
                                a,
                                l10n: AppLocalizations.of(ctx),
                              ),
                            ),
                            subtitle: Text(
                              accels.isEmpty
                                  ? AppLocalizations.of(ctx).keybindsNone
                                  : accels
                                        .map(
                                          (
                                            a,
                                          ) => PlayerShortcutsService.formatAcceleratorForDisplay(
                                            PlayerShortcutsService.normalizeAccelerator(
                                              a,
                                            ),
                                            useMacSymbols: Platform.isMacOS,
                                          ),
                                        )
                                        .join(', '),
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                            trailing: Wrap(
                              spacing: 4,
                              children: [
                                IconButton(
                                  tooltip: l10n.actionSetNewBinding,
                                  icon: const Icon(Icons.edit, size: 18),
                                  onPressed: () async {
                                    final accel = await captureKeybind(ctx);
                                    if (accel == null || !ctx.mounted) return;
                                    final other =
                                        PlayerShortcutsService.actionUsing(
                                          accel,
                                          current,
                                          except: a,
                                          includeAdvanced: settings
                                              .advancedPlaybackToolsEnabled,
                                        );
                                    if (other != null) {
                                      final move = await _confirmReassign(
                                        ctx,
                                        accelerator: accel,
                                        from: other,
                                        to: a,
                                      );
                                      if (!move || !ctx.mounted) return;
                                      _unbind(current, other, accel);
                                    }
                                    current[a.name] = [accel];
                                    settings.keybinds = current;
                                    setLocal(() {});
                                  },
                                ),
                                IconButton(
                                  tooltip: l10n.actionResetToDefault,
                                  icon: const Icon(Icons.refresh, size: 18),
                                  onPressed: () async {
                                    final next = Map.of(current)
                                      ..remove(a.name);
                                    for (final accel
                                        in defaultKeybinds[a] ??
                                            const <String>[]) {
                                      final other =
                                          PlayerShortcutsService.actionUsing(
                                            accel,
                                            next,
                                            except: a,
                                            includeAdvanced: settings
                                                .advancedPlaybackToolsEnabled,
                                          );
                                      if (other == null) continue;
                                      final move = await _confirmReassign(
                                        ctx,
                                        accelerator: accel,
                                        from: other,
                                        to: a,
                                      );
                                      if (!move || !ctx.mounted) return;
                                      _unbind(next, other, accel);
                                    }
                                    current
                                      ..clear()
                                      ..addAll(next);
                                    settings.keybinds = current;
                                    setLocal(() {});
                                  },
                                ),
                              ],
                            ),
                          );
                        }),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  settings.resetKeybinds();
                  current.clear();
                  setLocal(() {});
                },
                child: Text(l10n.actionResetAll),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(l10n.actionClose),
              ),
            ],
          );
        },
      );
    },
  );
}

/// Takes [accelerator] away from [action] in [keybinds].
void _unbind(
  Map<String, List<String>> keybinds,
  PlayerShortcutAction action,
  String accelerator,
) {
  keybinds[action.name] = [
    for (final bound
        in keybinds[action.name] ?? defaultKeybinds[action] ?? const <String>[])
      if (!PlayerShortcutsService.sameAccelerator(bound, accelerator)) bound,
  ];
}

Future<bool> _confirmReassign(
  BuildContext context, {
  required String accelerator,
  required PlayerShortcutAction from,
  required PlayerShortcutAction to,
}) async {
  final l10n = AppLocalizations.of(context);
  final display = PlayerShortcutsService.formatAcceleratorForDisplay(
    accelerator,
    useMacSymbols: Platform.isMacOS,
  );
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.dialogKeybindConflictTitle),
      content: Text(
        l10n.keybindConflictBody(
          display,
          shortcutActionLabel(from, l10n: l10n),
          shortcutActionLabel(to, l10n: l10n),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(l10n.actionReassign),
        ),
      ],
    ),
  );
  return confirmed == true;
}

Future<String?> captureKeybind(BuildContext context) async {
  final node = FocusNode();
  String? captured;
  var reserved = false;
  var saved = false;
  PlayerShortcutsService.captureInProgress = true;
  try {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final l10n = AppLocalizations.of(ctx);
          return AlertDialog(
            title: Text(l10n.dialogKeyCaptureTitle),
            content: SizedBox(
              width: dialogWidth(ctx, 320),
              child: Focus(
                autofocus: true,
                focusNode: node,
                onKeyEvent: (n, e) {
                  if (e is! KeyDownEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.escape) {
                    Navigator.pop(ctx);
                    return KeyEventResult.handled;
                  }
                  // Focus traversal and button activation must keep working.
                  if (e.logicalKey == LogicalKeyboardKey.tab ||
                      e.logicalKey == LogicalKeyboardKey.enter ||
                      e.logicalKey == LogicalKeyboardKey.numpadEnter) {
                    return KeyEventResult.ignored;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.f1 ||
                      e.logicalKey == LogicalKeyboardKey.question ||
                      (e.logicalKey == LogicalKeyboardKey.slash &&
                          HardwareKeyboard.instance.isShiftPressed)) {
                    reserved = true;
                    setLocal(() {});
                    return KeyEventResult.handled;
                  }
                  if (e.logicalKey != LogicalKeyboardKey.controlLeft &&
                      e.logicalKey != LogicalKeyboardKey.controlRight &&
                      e.logicalKey != LogicalKeyboardKey.shiftLeft &&
                      e.logicalKey != LogicalKeyboardKey.shiftRight &&
                      e.logicalKey != LogicalKeyboardKey.altLeft &&
                      e.logicalKey != LogicalKeyboardKey.altRight &&
                      e.logicalKey != LogicalKeyboardKey.metaLeft &&
                      e.logicalKey != LogicalKeyboardKey.metaRight) {
                    captured = PlayerShortcutsService.acceleratorFromEvent(e);
                    reserved = false;
                    setLocal(() {});
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: Container(
                  padding: const EdgeInsets.all(20),
                  alignment: Alignment.center,
                  child: Text(
                    reserved
                        ? l10n.keyCaptureReserved
                        : captured ?? l10n.keyCaptureWaiting,
                    style: Theme.of(ctx).textTheme.titleMedium,
                  ),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(l10n.actionCancel),
              ),
              TextButton(
                onPressed: captured == null
                    ? null
                    : () {
                        saved = true;
                        Navigator.pop(ctx);
                      },
                child: Text(l10n.actionSave),
              ),
            ],
          );
        },
      ),
    );
  } finally {
    PlayerShortcutsService.captureInProgress = false;
    node.dispose();
  }
  return saved ? captured : null;
}
