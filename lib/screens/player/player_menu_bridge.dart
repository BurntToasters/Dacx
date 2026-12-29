import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../services/instance_mode_service.dart';
import '../../services/settings_service.dart';
import 'player_open_actions.dart';

class PlayerMenuBridge {
  PlayerMenuBridge({
    required this.settings,
    required this.open,
    required this.isActive,
    required this.onCheckForUpdates,
    required this.onOpenPreferences,
  });

  final SettingsService settings;
  final PlayerOpenActions open;
  final bool Function() isActive;
  final Future<void> Function() onCheckForUpdates;
  final void Function() onOpenPreferences;

  List<String>? _recentFilesSent;

  void dispose() {
    if (Platform.isMacOS) {
      settings.removeListener(_onRecentFilesMaybeChanged);
      const MethodChannel(InstanceModeService.windowMethodChannelName)
          .setMethodCallHandler(null);
    }
  }

  void _onRecentFilesMaybeChanged() {
    final files = settings.recentFiles;
    if (listEquals(files, _recentFilesSent)) return;
    _recentFilesSent = List<String>.of(files);
    unawaited(
      const MethodChannel(InstanceModeService.windowMethodChannelName)
          .invokeMethod<void>(InstanceModeService.recentFilesChangedMethod),
    );
  }

  /// macOS application menu → Flutter (Preferences, updates, File menu).
  void initialize() {
    if (!Platform.isMacOS) return;
    const channel = MethodChannel(InstanceModeService.windowMethodChannelName);
    channel.setMethodCallHandler((call) async {
      if (!isActive()) return null;
      switch (call.method) {
        case InstanceModeService.checkForUpdatesMethod:
          await onCheckForUpdates();
          return null;
        case InstanceModeService.openPreferencesMethod:
          onOpenPreferences();
          return null;
        case InstanceModeService.openFileMethod:
          unawaited(open.openFile());
          return null;
        case InstanceModeService.openFolderMethod:
          unawaited(open.openFolder());
          return null;
        case InstanceModeService.openPlaylistMethod:
          unawaited(open.openPlaylistPicker());
          return null;
        case InstanceModeService.openUrlMethod:
          unawaited(open.openUrl());
          return null;
        case InstanceModeService.reopenLastMethod:
          unawaited(open.reopenLastFile());
          return null;
        case InstanceModeService.savePlaylistMethod:
          unawaited(open.exportPlaylistQueue());
          return null;
        case InstanceModeService.newWindowMethod:
          unawaited(InstanceModeService.openNewWindow());
          return null;
        case InstanceModeService.clearRecentFilesMethod:
          open.clearRecentFiles();
          return null;
        case InstanceModeService.openRecentMethod:
          final path = call.arguments;
          if (path is String && path.trim().isNotEmpty) {
            open.loadRecentFile(path.trim());
          }
          return null;
        case InstanceModeService.getRecentFilesMethod:
          await settings.pruneRecentFiles(notifyListeners: false);
          return settings.recentFiles;
        default:
          return null;
      }
    });
    if (_recentFilesSent == null) {
      _recentFilesSent = List<String>.of(settings.recentFiles);
      settings.addListener(_onRecentFilesMaybeChanged);
    }
  }
}
