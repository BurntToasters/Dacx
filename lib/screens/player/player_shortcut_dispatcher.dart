import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../services/player_shortcuts_service.dart';
import '../../services/settings_service.dart';

class PlayerShortcutDispatcher {
  PlayerShortcutDispatcher({
    required this.settings,
    required this.isActive,
    required this.routeIsCurrent,
    required this.hasMedia,
    required this.isEndDrawerOpen,
    required this.onEscape,
    required this.onShowHelp,
    required this.onAction,
    this.onTraversalKey,
  });

  final SettingsService settings;
  final bool Function() isActive;
  final bool Function() routeIsCurrent;
  final bool Function() hasMedia;
  final bool Function() isEndDrawerOpen;
  final KeyEventResult Function() onEscape;
  final VoidCallback onShowHelp;
  final KeyEventResult Function(PlayerShortcutAction action) onAction;
  final VoidCallback? onTraversalKey;

  final FocusNode focusNode = FocusNode(
    debugLabel: 'player-shortcuts',
    skipTraversal: true,
  );

  FocusNode? _overlayFocus;

  void attach() {
    HardwareKeyboard.instance.addHandler(_onGlobalKey);
    FocusManager.instance.addListener(_rememberOverlayFocus);
  }

  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onGlobalKey);
    FocusManager.instance.removeListener(_rememberOverlayFocus);
    focusNode.dispose();
  }

  /// Saves the focused node on a dialog or page above the player.
  void rememberFocus() => _rememberOverlayFocus();

  bool _focusInPath() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    return primary == focusNode || primary.ancestors.contains(focusNode);
  }

  bool _isEditableFocus(FocusNode primary) {
    final ctx = primary.context;
    if (ctx == null) return false;
    return ctx.findAncestorStateOfType<EditableTextState>() != null;
  }

  bool _onGlobalKey(KeyEvent event) {
    if (PlayerShortcutsService.captureInProgress) return false;
    if (!isActive()) return false;
    if (_focusInPath()) return false;
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && _isEditableFocus(primary)) return false;
    return handleKeyEvent(focusNode, event, settingsOnly: !routeIsCurrent()) ==
        KeyEventResult.handled;
  }

  void restoreFocus({bool refocusNativeWindow = true}) {
    if (!isActive()) return;
    if (!routeIsCurrent()) {
      _restoreOverlayFocus();
    } else if (focusNode.canRequestFocus) {
      _overlayFocus = null;
      focusNode.requestFocus();
    }
    if (refocusNativeWindow) {
      unawaited(
        windowManager.focus().catchError((_) {
          // Refocus is best effort; the key press is already handled.
        }),
      );
    }
  }

  void _rememberOverlayFocus() {
    if (routeIsCurrent()) {
      _overlayFocus = null;
      return;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || primary.context == null) return;
    if (primary == focusNode || primary.ancestors.contains(focusNode)) return;
    _overlayFocus = primary;
  }

  void _restoreOverlayFocus() {
    final saved = _overlayFocus;
    if (saved != null && saved.context != null && saved.canRequestFocus) {
      saved.requestFocus();
      return;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return;
    if (primary == focusNode || primary.ancestors.contains(focusNode)) {
      focusNode.unfocus();
    }
  }

  KeyEventResult handleKeyEvent(
    FocusNode node,
    KeyEvent event, {
    bool settingsOnly = false,
  }) {
    if (!settingsOnly &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.tab) {
      onTraversalKey?.call();
      return KeyEventResult.ignored;
    }
    final hk = HardwareKeyboard.instance;
    final pressed = LogicalKeyboardKey.expandSynonyms(hk.logicalKeysPressed);
    final controlPressed =
        hk.isControlPressed || pressed.contains(LogicalKeyboardKey.control);
    final metaPressed =
        hk.isMetaPressed || pressed.contains(LogicalKeyboardKey.meta);
    final shiftPressed =
        hk.isShiftPressed || pressed.contains(LogicalKeyboardKey.shift);
    final altPressed =
        hk.isAltPressed || pressed.contains(LogicalKeyboardKey.alt);
    if (!settingsOnly &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        !metaPressed &&
        !controlPressed &&
        !shiftPressed &&
        !altPressed) {
      return onEscape();
    }
    if (!settingsOnly &&
        event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.f1 ||
            (event.logicalKey == LogicalKeyboardKey.question) ||
            (event.logicalKey == LogicalKeyboardKey.slash && shiftPressed))) {
      onShowHelp();
      return KeyEventResult.handled;
    }
    final custom = settings.keybinds;
    var shortcut = PlayerShortcutsService.resolve(
      event: event,
      hasMedia: hasMedia(),
      isMetaPressed: metaPressed,
      isControlPressed: controlPressed,
      isShiftPressed: shiftPressed,
      isAltPressed: altPressed,
      customBindings: custom.isEmpty ? null : custom,
    );
    if (shortcut == null && settings.advancedPlaybackToolsEnabled) {
      shortcut = PlayerShortcutsService.resolveAdvanced(
        event: event,
        isMetaPressed: metaPressed,
        isControlPressed: controlPressed,
        isShiftPressed: shiftPressed,
        isAltPressed: altPressed,
        customBindings: custom.isEmpty ? null : custom,
      );
    }

    if (shortcut == null) return KeyEventResult.ignored;
    if (settingsOnly && shortcut != PlayerShortcutAction.openSettings) {
      return KeyEventResult.ignored;
    }

    if (isEndDrawerOpen()) {
      switch (shortcut) {
        case PlayerShortcutAction.seekForward:
        case PlayerShortcutAction.seekBack:
        case PlayerShortcutAction.seekForwardLarge:
        case PlayerShortcutAction.seekBackLarge:
        case PlayerShortcutAction.volumeUp:
        case PlayerShortcutAction.volumeDown:
          return KeyEventResult.ignored;
        default:
          break;
      }
    }

    return onAction(shortcut);
  }
}
