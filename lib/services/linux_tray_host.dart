import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

/// Finds out whether a Linux desktop shows this app's tray icon. The tray
/// plugin reports no error when it does not.
class LinuxTrayHost {
  static const _watchers = [
    'org.kde.StatusNotifierWatcher',
    'com.canonical.StatusNotifierWatcher',
  ];
  static const Duration _timeout = Duration(seconds: 1);

  static Future<bool> showsIcon({
    @visibleForTesting DBusClient Function()? connect,
  }) async {
    DBusClient? bus;
    try {
      bus = connect?.call() ?? DBusClient.session();
      return await _ask(bus).timeout(_timeout);
    } catch (e) {
      if (kDebugMode) debugPrint('Dacx: no tray found: $e');
      return false;
    } finally {
      // Not awaited: a bus that does not answer never closes either.
      if (bus != null) {
        unawaited(
          bus.close().catchError((Object e) {
            if (kDebugMode) debugPrint('Dacx: tray bus close failed: $e');
          }),
        );
      }
    }
  }

  static Future<bool> _ask(DBusClient bus) async {
    final names = await bus.listNames();
    // The plugin owns this name while its icon is offered. A Flatpak may not.
    final icon = 'org.kde.StatusNotifierItem-$pid-';
    if (!names.any((name) => name.startsWith(icon))) return false;
    for (final watcher in _watchers) {
      if (!names.contains(watcher)) continue;
      final shown = await DBusRemoteObject(
        bus,
        name: watcher,
        path: DBusObjectPath('/StatusNotifierWatcher'),
      ).getProperty(watcher, 'IsStatusNotifierHostRegistered');
      if (shown.asBoolean()) return true;
    }
    return false;
  }
}
