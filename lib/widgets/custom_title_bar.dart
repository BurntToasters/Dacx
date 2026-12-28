import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/app_localizations.dart';
import '../theme/emphasis_colors.dart';
import '../theme/glass_decorations.dart';

/// Custom title bar for Windows and macOS. Returns [SizedBox.shrink] on Linux.
class CustomTitleBar extends StatefulWidget {
  const CustomTitleBar({
    super.key,
    this.title = 'Dacx',
    this.onLeaveFullscreen,
  });

  /// Set while the window is fullscreen. The window buttons and a double-click
  /// then leave fullscreen instead of changing the window underneath it.
  final Future<void> Function()? onLeaveFullscreen;

  /// Tests show the window buttons on any host; null keeps the platform rule.
  @visibleForTesting
  static bool? debugWindowControlsOverride;

  /// Text shown next to the icon; long text is cut with an ellipsis.
  final String title;

  @override
  State<CustomTitleBar> createState() => _CustomTitleBarState();
}

class _CustomTitleBarState extends State<CustomTitleBar> with WindowListener {
  bool _isMaximized = false;
  // On Windows, assume the native caption is still visible until the first
  // probe proves otherwise. This avoids the visual race where our custom
  // Dacx label/icon render alongside the native min/max/close buttons during
  // the brief startup window before TitleBarStyle.hidden takes effect.
  bool _nativeCaptionVisible = Platform.isWindows;
  // Until the first probe confirms hidden, suppress our own window control
  // buttons (min/max/close) so they cannot render on top of native ones
  // during the brief startup window where Windows may still draw the native
  // caption before TitleBarStyle.hidden takes effect.
  bool _customControlsConfirmed = !Platform.isWindows;
  static const List<int> _startupProbeDelaysMs = [16, 50, 150, 350, 800, 1600];
  int _startupProbeIndex = 0;
  Timer? _startupProbeTimer;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isMaximized().then((v) {
      if (mounted) setState(() => _isMaximized = v);
    });
    if (Platform.isWindows) {
      _scheduleNextStartupProbe();
    } else {
      unawaited(_refreshNativeCaptionVisibility());
    }
  }

  void _scheduleNextStartupProbe() {
    if (!mounted || _startupProbeIndex >= _startupProbeDelaysMs.length) return;
    final delayMs = _startupProbeDelaysMs[_startupProbeIndex++];
    _startupProbeTimer?.cancel();
    _startupProbeTimer = Timer(Duration(milliseconds: delayMs), () async {
      if (!mounted) return;
      await _refreshNativeCaptionVisibility();
      if (!mounted) return;
      if (!_nativeCaptionVisible && !_customControlsConfirmed) {
        setState(() => _customControlsConfirmed = true);
      }
      _scheduleNextStartupProbe();
    });
  }

  @override
  void dispose() {
    _startupProbeTimer?.cancel();
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() {
    setState(() => _isMaximized = true);
    unawaited(_refreshNativeCaptionVisibility());
  }

  @override
  void onWindowUnmaximize() {
    setState(() => _isMaximized = false);
    unawaited(_refreshNativeCaptionVisibility());
  }

  @override
  void onWindowFocus() => unawaited(_refreshNativeCaptionVisibility());

  @override
  void onWindowRestore() => unawaited(_refreshNativeCaptionVisibility());

  Future<void> _refreshNativeCaptionVisibility() async {
    if (!Platform.isWindows) return;
    try {
      var titleBarHeight = await windowManager.getTitleBarHeight();
      var nativeCaptionVisible = titleBarHeight > 8;
      if (nativeCaptionVisible) {
        // Re-apply the hidden style and re-measure. Some Windows builds need a
        // couple of attempts before the caption is actually removed.
        for (var attempt = 0; attempt < 4 && nativeCaptionVisible; attempt++) {
          await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
          await Future<void>.delayed(Duration(milliseconds: 60 + attempt * 40));
          titleBarHeight = await windowManager.getTitleBarHeight();
          nativeCaptionVisible = titleBarHeight > 8;
        }
      }
      if (mounted && nativeCaptionVisible != _nativeCaptionVisible) {
        setState(() => _nativeCaptionVisible = nativeCaptionVisible);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: refreshNativeCaptionVisibility failed: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Linux has no in-app title bar, but tests opt in to the Windows controls
    // through [CustomTitleBar.debugWindowControlsOverride].
    if (((!Platform.isWindows && !Platform.isMacOS) &&
            CustomTitleBar.debugWindowControlsOverride != true) ||
        (Platform.isWindows && _nativeCaptionVisible)) {
      return const SizedBox.shrink();
    }

    final colorScheme = Theme.of(context).colorScheme;
    final isMac = Platform.isMacOS;
    final l10n = AppLocalizations.of(context);

    final showWindowControls =
        CustomTitleBar.debugWindowControlsOverride ?? !isMac;
    final leaveFullscreen = widget.onLeaveFullscreen;
    final restores = _isMaximized || leaveFullscreen != null;

    return GlassChrome(
      height: isMac ? 38 : 32,
      child: Row(
        children: [
          // Only the title area drags and maximises; the buttons sit outside it.
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: leaveFullscreen != null
                  ? null
                  : (_) => unawaited(windowManager.startDragging()),
              onDoubleTap: () async {
                if (leaveFullscreen != null) {
                  await leaveFullscreen();
                } else if (await windowManager.isMaximized()) {
                  await windowManager.unmaximize();
                } else {
                  await windowManager.maximize();
                }
              },
              child: SizedBox.expand(
                child: Row(
                  children: [
                    SizedBox(width: isMac ? 72 : 12),
                    Icon(
                      Icons.play_circle_outline,
                      size: 16,
                      color: colorScheme.primary.withValues(alpha: 0.92),
                    ),
                    const SizedBox(width: 8),
                    // Expanded, not Flexible plus a spacer: two flex children
                    // split the free space and push the buttons off the right edge.
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.textStrong,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (showWindowControls && _customControlsConfirmed) ...[
            _WindowButton(
              icon: Icons.minimize,
              semanticLabel: l10n.windowMinimize,
              onPressed: () async {
                // Windows ignores a minimize request in fullscreen.
                await leaveFullscreen?.call();
                await windowManager.minimize();
              },
              hoverColor: colorScheme.hoverFill,
              iconColor: colorScheme.textMedium,
            ),
            _WindowButton(
              icon: restores ? Icons.filter_none : Icons.crop_square,
              iconSize: restores ? 14 : 16,
              semanticLabel: restores
                  ? l10n.windowRestore
                  : l10n.windowMaximize,
              onPressed: () async {
                if (leaveFullscreen != null) {
                  await leaveFullscreen();
                } else if (_isMaximized) {
                  await windowManager.unmaximize();
                } else {
                  await windowManager.maximize();
                }
              },
              hoverColor: colorScheme.hoverFill,
              iconColor: colorScheme.textMedium,
            ),
            _WindowButton(
              icon: Icons.close,
              semanticLabel: l10n.windowClose,
              onPressed: windowManager.close,
              hoverColor: Colors.red,
              hoverIconColor: Colors.white,
              iconColor: colorScheme.textMedium,
            ),
          ],
        ],
      ),
    );
  }
}

class _WindowButton extends StatefulWidget {
  final IconData icon;
  final double iconSize;
  final VoidCallback onPressed;
  final Color hoverColor;
  final Color iconColor;
  final Color? hoverIconColor;
  final String semanticLabel;

  const _WindowButton({
    required this.icon,
    this.iconSize = 16,
    required this.onPressed,
    required this.hoverColor,
    required this.iconColor,
    required this.semanticLabel,
    this.hoverIconColor,
  });

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            width: 46,
            height: 32,
            color: _hovering ? widget.hoverColor : Colors.transparent,
            child: Center(
              child: AnimatedScale(
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOutCubic,
                scale: _hovering ? 1.05 : 1.0,
                child: Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: _hovering && widget.hoverIconColor != null
                      ? widget.hoverIconColor
                      : widget.iconColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
