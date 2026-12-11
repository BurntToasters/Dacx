import 'dart:ui';

import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../services/settings_service.dart';

/// Keeps a restored position only when its title bar is reachable on a real
/// display work area. Screen data is best-effort and must not delay launch.
Future<Offset?> visibleWindowPosition(
  Offset? position,
  Size size, {
  Future<List<Rect>> Function()? readWorkAreas,
}) async {
  if (position == null) return null;
  if (!position.dx.isFinite ||
      !position.dy.isFinite ||
      !size.width.isFinite ||
      !size.height.isFinite ||
      size.width <= 0 ||
      size.height <= 0) {
    return null;
  }
  try {
    final areas = await (readWorkAreas ?? _displayWorkAreas)().timeout(
      const Duration(seconds: 1),
    );
    final valid = areas.where(
      (area) =>
          area.left.isFinite &&
          area.top.isFinite &&
          area.right.isFinite &&
          area.bottom.isFinite &&
          !area.isEmpty,
    );
    if (valid.isEmpty) return position;
    final title = Rect.fromLTWH(
      position.dx,
      position.dy,
      size.width,
      size.height.clamp(0, 40).toDouble(),
    );
    for (final area in valid) {
      final visible = title.intersect(area);
      if (visible.width >= size.width.clamp(0, 80) &&
          visible.height >= size.height.clamp(0, 20)) {
        return position;
      }
    }
    return null;
  } catch (_) {
    // Unknown monitor bounds must not reset a valid multi-monitor position.
    return position;
  }
}

Future<List<Rect>> _displayWorkAreas() async {
  final displays = await screenRetriever.getAllDisplays();
  return [
    for (final display in displays)
      if (display.visiblePosition != null)
        display.visiblePosition! & (display.visibleSize ?? display.size),
  ];
}

Future<void> restoreWindowGeometry(
  SettingsService settings, {
  Offset? position,
}) async {
  if (position != null) {
    await windowManager.setPosition(position);
  }
  if (settings.rememberWindow && settings.windowMaximized) {
    await windowManager.maximize();
  }
}
