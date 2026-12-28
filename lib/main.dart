import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_acrylic/flutter_acrylic.dart';
import 'package:macos_window_utils/macos_window_utils.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:window_manager/window_manager.dart';

import 'app/startup_file_requests.dart';
import 'app/window_startup.dart';
import 'l10n/app_localizations.dart';
import 'l10n/app_localizations_en.dart';
import 'playback/native_runtime_probe.dart';
import 'screens/player_screen.dart';
import 'services/app_exit_hooks.dart';
import 'services/debug_log_service.dart';
import 'services/error_log_store.dart';
import 'services/hardware_acceleration_service.dart';
import 'services/instance_mode_service.dart';
import 'services/player_remote.dart';
import 'services/macos_install_location_service.dart';
import 'services/merging_preferences_store.dart';
import 'services/playlist_service.dart';
import 'services/preferences_recovery.dart';
import 'services/resume_position_store.dart';
import 'services/settings_service.dart';
import 'services/tray_service.dart';
import 'services/trusted_http.dart';
import 'services/update_service.dart';
import 'services/window_metrics.dart';
import 'theme/window_visual_inputs.dart';
import 'theme/window_visuals.dart';
import 'widgets/missing_playback_runtime_app.dart';

part 'app/main_startup.dart';
part 'app/main_shell_types.dart';
part 'app/main_install_location_warning.dart';

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  _installKeyboardStateRecovery();
  final playbackRuntimeReady = _ensurePlaybackRuntime();
  await Window.initialize();

  // Legacy Windows and Linux stores rewrite a cached copy of the whole file.
  if (Platform.isWindows || Platform.isLinux) {
    SharedPreferencesStorePlatform.instance = MergingPreferencesStore();
  }

  String? recoveredPreferences;
  final prefs = await PreferencesRecovery.load(
    onRecovered: (movedTo) => recoveredPreferences = movedTo,
  );
  final settings = SettingsService(
    prefs,
    resumeStore: FileResumePositionStore(
      p.join(
        p.dirname(InstanceModeService.flagFilePath()),
        'resume_positions.json',
      ),
      maxEntries: SettingsService.maxResumeEntries,
    ),
  );
  unawaited(settings.syncInstanceModeFlag());
  final debugLog = DebugLogService(
    isEnabled: () => settings.debugModeEnabled,
    errorStore: ErrorLogStore.forCurrentUser(),
  );
  if (recoveredPreferences != null) {
    debugLog.log(
      category: DebugLogCategory.error,
      event: 'preferences_recovered',
      message: 'Unreadable preferences were moved aside; defaults loaded.',
      details: {'moved_to': recoveredPreferences},
      severity: DebugSeverity.error,
    );
  }
  _installAsyncErrorHandler(debugLog);
  _installFrameworkErrorLogging(debugLog);
  // Prime macOS hardware-acceleration probes off the UI isolate so the first
  // frame is not blocked by sysctl + system_profiler subprocesses. Awaited
  // before runApp: PlayerScreen reads the result in initState and would
  // otherwise rerun the probes synchronously. No-op elsewhere.
  final hardwareProbe = HardwareAccelerationService.prime();
  if (Platform.isWindows) {
    unawaited(primeWindowsTlsTrust());
  }

  await windowManager.ensureInitialized();

  // Restore saved window geometry or use defaults.
  final savedSize = settings.rememberWindow ? settings.windowSize : null;
  var savedPos = settings.rememberWindow ? settings.windowPosition : null;

  savedPos = await visibleWindowPosition(
    savedPos,
    savedSize ?? const Size(960, 600),
  );

  final windowOptions = WindowOptions(
    size: savedSize ?? const Size(960, 600),
    minimumSize: WindowMetrics.normalMinimumSize,
    center: savedPos == null,
    title: 'Dacx',
    backgroundColor: Colors.transparent,
    titleBarStyle: Platform.isWindows || Platform.isMacOS
        ? TitleBarStyle.hidden
        : TitleBarStyle.normal,
  );

  final windowReady = Completer<void>();
  final firstFrameReady = Completer<void>();
  var windowShown = false;

  Future<void> applyHiddenTitleBarBestEffort() async {
    if (!Platform.isWindows && !Platform.isMacOS) return;
    try {
      await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: setTitleBarStyle failed: $e');
      }
    }
  }

  Future<void> nudgeWindowSurface() async {
    if (!Platform.isWindows) return;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (await windowManager.isMaximized() ||
          await windowManager.isFullScreen()) {
        return;
      }
      final size = await windowManager.getSize();
      await windowManager.setSize(Size(size.width + 1, size.height + 1));
      await windowManager.setSize(size);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: window surface nudge failed: $e');
      }
    }
  }

  Future<void> showWindowIfReady() async {
    if (windowShown ||
        !windowReady.isCompleted ||
        !firstFrameReady.isCompleted) {
      return;
    }
    windowShown = true;
    await windowManager.show();
    await windowManager.focus();
    await nudgeWindowSurface();
  }

  unawaited(
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      try {
        await restoreWindowGeometry(settings, position: savedPos);
        await windowManager.setAlwaysOnTop(settings.alwaysOnTop);
        await applyHiddenTitleBarBestEffort();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: startup window operations failed: $e');
        }
      } finally {
        if (!windowReady.isCompleted) {
          windowReady.complete();
        }
      }
      await showWindowIfReady();
    }),
  );
  if (!playbackRuntimeReady) {
    runApp(MissingPlaybackRuntimeApp(onQuit: () => exit(0)));
  } else {
    // Sanitize only here: the asynchronous source-load flow validates paths
    // off the UI isolate, so a stale mounted volume cannot block the first
    // frame or the window-show fallback.
    final startupFiles = StartupFileRequests.fromArgs(
      args,
      isWindows: Platform.isWindows,
      newInstanceFlag: InstanceModeService.newInstanceFlag,
      maxItems: PlaylistService.maxQueueItems,
    );
    final updateService = UpdateService(debugLog: debugLog, debugSource: 'app');
    await hardwareProbe;
    runApp(
      DacxApp(
        settings: settings,
        debugLog: debugLog,
        updateService: updateService,
        initialFile: startupFiles.initialFile,
        initialQueueFiles: startupFiles.queueFiles,
      ),
    );
  }

  WidgetsBinding.instance.addPostFrameCallback((_) async {
    if (!firstFrameReady.isCompleted) {
      firstFrameReady.complete();
    }
    await showWindowIfReady();
  });

  unawaited(
    Future<void>.delayed(const Duration(milliseconds: 600), () async {
      if (windowShown) return;
      if (!windowReady.isCompleted) {
        windowReady.complete();
      }
      if (!firstFrameReady.isCompleted) {
        firstFrameReady.complete();
      }
      await showWindowIfReady();
    }),
  );
}

class DacxApp extends StatefulWidget {
  final SettingsService settings;
  final DebugLogService debugLog;
  final UpdateService updateService;
  final String? initialFile;
  final List<String> initialQueueFiles;
  final bool Function() shouldWarnForInstallLocation;
  final Widget Function(BuildContext context, SettingsService settings)?
  homeBuilder;
  final VoidCallback? onMaterialAppBuild;
  final Widget Function(
    BuildContext context,
    SettingsService settings,
    ValueChanged<bool> onCompactModeChanged,
  )?
  playerHomeBuilder;

  const DacxApp({
    super.key,
    required this.settings,
    required this.debugLog,
    required this.updateService,
    this.initialFile,
    this.initialQueueFiles = const [],
    this.shouldWarnForInstallLocation =
        MacosInstallLocationService.shouldWarnForCurrentApp,
    @visibleForTesting this.homeBuilder,
    @visibleForTesting this.onMaterialAppBuild,
    @visibleForTesting this.playerHomeBuilder,
  });

  @override
  State<DacxApp> createState() => _DacxAppState();
}

class _DacxAppState extends State<DacxApp>
    with WindowListener, WidgetsBindingObserver {
  bool _applyingWindowVisuals = false;
  bool _pendingWindowVisuals = false;
  bool _pendingWindowNudge = false;
  Timer? _geometrySaveDebounce;
  bool _inMiniPlayer = false;
  _ThemeBundle? _cachedThemes;
  _ThemeInputs? _cachedThemeInputs;
  late final TrayService _tray;
  final PlayerRemote _playerRemote = PlayerRemote();
  bool _trayLabelsSynced = false;
  late WindowVisualInputs _visualInputs;
  late _ShellInputs _shell;
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  late bool _minimizeToTray;

  bool _isEffectiveBlurEnabled(SettingsService settings) {
    if (!settings.windowBlurEnabled) return false;
    // Win/mac blur is a graduated Appearance setting.
    if (Platform.isWindows || Platform.isMacOS) return true;
    // Linux compositor blur stays behind Experimental Features.
    if (Platform.isLinux) {
      return settings.experimentalFeaturesEnabled &&
          settings.linuxCompositorBlurExperimental;
    }
    return false;
  }

  /// Window opacity slider applies on Win/mac always; on Linux only with
  /// Experimental Features (pairs with compositor blur).
  bool _windowOpacityAllowed(SettingsService settings) {
    if (Platform.isWindows || Platform.isMacOS) return true;
    if (Platform.isLinux) return settings.experimentalFeaturesEnabled;
    return false;
  }

  bool _shouldBypassNativeOpacity(bool blurEnabled) {
    if (!blurEnabled) return false;
    return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  }

  static const MethodChannel _windowVisualsChannel = MethodChannel(
    'run.rosie.dacx/window/methods',
  );

  Future<void> _clearWindowsLayeredStyle() async {
    if (!Platform.isWindows) return;
    try {
      await _windowVisualsChannel.invokeMethod<bool>('clearLayeredStyle');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: clearLayeredStyle failed: $e');
      }
    }
  }

  /// macOS vibrancy: await material set (flutter_acrylic's setEffect does not),
  /// force alpha=1, active blur state, and appearance so NSVisualEffectView
  /// actually composites the desktop behind the window.
  Future<void> _applyMacOSBlur({required double strength}) async {
    final dark = _isDarkMode();
    // Prefer materials that blur desktop content (research: windowBackground
    // is mostly opaque wallpaper-tint and reads as "no blur").
    final material = switch (strength) {
      < 0.25 => NSVisualEffectViewMaterial.underWindowBackground,
      < 0.50 => NSVisualEffectViewMaterial.hudWindow,
      < 0.75 => NSVisualEffectViewMaterial.sidebar,
      _ => NSVisualEffectViewMaterial.fullScreenUI,
    };
    try {
      // Ensure window alpha is fully opaque; alpha < 1 fades the whole
      // window including the vibrancy layer into sharp transparency.
      await WindowManipulator.setWindowAlphaValue(1.0);
      await WindowManipulator.setWindowBackgroundColorToClear();
      await WindowManipulator.makeTitlebarTransparent();
      await WindowManipulator.enableFullSizeContentView();
      await WindowManipulator.hideTitle();
      await WindowManipulator.setMaterial(material);
      await WindowManipulator.setNSVisualEffectViewState(
        NSVisualEffectViewState.active,
      );
      await WindowManipulator.overrideMacOSBrightness(dark: dark);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: macOS blur apply failed: $e');
      }
      // Fallback through flutter_acrylic in case direct manipulator failed.
      try {
        final effect = switch (strength) {
          < 0.25 => WindowEffect.underWindowBackground,
          < 0.50 => WindowEffect.hudWindow,
          < 0.75 => WindowEffect.sidebar,
          _ => WindowEffect.fullScreenUI,
        };
        await Window.setEffect(effect: effect, dark: dark);
        await Window.setBlurViewState(MacOSBlurViewState.active);
      } catch (e2) {
        if (kDebugMode) {
          debugPrint('Dacx: macOS blur fallback failed: $e2');
        }
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _tray = TrayService(onQuit: _quit, remote: _playerRemote);
    widget.debugLog.logLazy(
      category: DebugLogCategory.system,
      event: 'app_init',
      detailsBuilder: () => {
        'platform': Platform.operatingSystem,
        'initial_file_present': widget.initialFile != null,
      },
    );
    WidgetsBinding.instance.addObserver(this);
    windowManager.addListener(this);
    _visualInputs = WindowVisualInputs.fromSettings(widget.settings);
    _shell = _readShellInputs(widget.settings);
    _minimizeToTray = widget.settings.minimizeToTray;
    widget.settings.addListener(_onSettingsChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_applyWindowVisualSettings());
      unawaited(_syncKeyboardState());
      unawaited(_syncMinimizeToTray());
    });
  }

  @override
  void dispose() {
    _geometrySaveDebounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    windowManager.removeListener(this);
    widget.settings.removeListener(_onSettingsChanged);
    unawaited(_tray.dispose());
    _playerRemote.dispose();
    widget.settings.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    widget.debugLog.logLazy(
      category: DebugLogCategory.system,
      event: 'settings_changed_notification',
      detailsBuilder: () => {
        'theme_mode': widget.settings.themeMode.name,
        'always_on_top': widget.settings.alwaysOnTop,
        'minimize_to_tray': widget.settings.minimizeToTray,
        'experimental_features': widget.settings.experimentalFeaturesEnabled,
      },
    );
    final visuals = WindowVisualInputs.fromSettings(widget.settings);
    if (visuals != _visualInputs) {
      _visualInputs = visuals;
      unawaited(_applyWindowVisualSettings());
    }
    final minimizeToTray = widget.settings.minimizeToTray;
    if (minimizeToTray != _minimizeToTray) {
      _minimizeToTray = minimizeToTray;
      unawaited(_syncMinimizeToTray());
    }
    final shell = _readShellInputs(widget.settings);
    if (shell != _shell) {
      setState(() => _shell = shell);
    }
  }

  _ShellInputs _readShellInputs(SettingsService s) {
    final blurEnabled = _isEffectiveBlurEnabled(s);
    final uiOpacityValue = _windowOpacityAllowed(s) ? s.windowOpacity : 1.0;
    const opacityMin = SettingsService.windowOpacityMin;
    final opacitySliderT = ((uiOpacityValue - opacityMin) / (1.0 - opacityMin))
        .clamp(0.0, 1.0);
    // Opacity slider → Flutter shell tint strength (native window opacity
    // stays at 1.0 so acrylic/vibrancy can composite). Floor at ~0.22 so
    // chrome stays readable over the blur.
    final blurUiOpacity =
        (Platform.isWindows || Platform.isMacOS || Platform.isLinux) &&
            blurEnabled
        ? lerpDouble(0.22, 0.82, Curves.easeOut.transform(opacitySliderT))!
        : 1.0;
    final popupAlpha = blurEnabled
        ? ((Platform.isWindows || Platform.isMacOS || Platform.isLinux)
              ? (blurUiOpacity + 0.12).clamp(0.0, 1.0)
              : 0.96)
        : 1.0;
    return _ShellInputs(
      themeMode: s.themeMode,
      theme: _ThemeInputs(
        seed: s.accentColor.color,
        blurEnabled: blurEnabled,
        blurStrength: s.windowBlurStrength,
        blurUiOpacity: blurUiOpacity,
        popupAlpha: popupAlpha,
      ),
    );
  }

  Future<void> _syncMinimizeToTray({AppLocalizations? l10n}) async {
    final enabled = widget.settings.minimizeToTray;
    try {
      // Native close must wait for exit hooks even when tray mode is off.
      await windowManager.setPreventClose(true);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: setPreventClose failed: $e');
      }
    }
    if (!TrayService.isSupported) return;
    if (enabled) {
      await _tray.init(
        labels: TrayLabels.fromL10n(l10n ?? AppLocalizationsEn()),
      );
    } else {
      final wasHidden = !(await windowManager.isVisible());
      await _tray.dispose();
      if (wasHidden) {
        try {
          await windowManager.show();
          await windowManager.focus();
        } catch (e) {
          if (kDebugMode) {
            debugPrint('Dacx: restore window after tray disable failed: $e');
          }
        }
      }
    }
  }

  /// Saves state that would otherwise die with the process: `destroy()` and
  /// Cmd+Q skip widget `dispose`.
  Future<void> _runExitHooks({bool hideWindow = false}) async {
    final pendingGeometry = _geometrySaveDebounce?.isActive ?? false;
    _geometrySaveDebounce?.cancel();
    if (pendingGeometry) {
      try {
        await _saveGeometry().timeout(AppExitHooks.defaultTimeout);
      } catch (_) {
        // Losing one geometry update must not block quitting.
      }
    }
    if (hideWindow) {
      try {
        // After the geometry read, which needs a mapped window on Linux.
        await windowManager.hide().timeout(AppExitHooks.defaultTimeout);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: hide on quit failed: $e');
        }
      }
    }
    await AppExitHooks.runAll();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    // Windows asks here first and then sends WM_CLOSE again, which reaches
    // onWindowClose. Running the hooks here too would delay hiding the window.
    // macOS also asks here after _quit() already ran them.
    if (!Platform.isWindows && !_quitting) await _runExitHooks();
    return AppExitResponse.exit;
  }

  bool _quitting = false;

  /// Ends the app from window close, tray Quit, and media-session quit.
  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    if (Platform.isWindows) {
      try {
        // From here a new launch must open its own window, not reach this one.
        await _windowVisualsChannel
            .invokeMethod<bool>('beginExit')
            .timeout(AppExitHooks.defaultTimeout);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: beginExit failed: $e');
        }
      }
    }
    // macOS keeps its own order: hiding a fullscreen window leaves a black
    // space until the process ends.
    await _runExitHooks(hideWindow: !Platform.isMacOS);
    try {
      await windowManager.setPreventClose(false);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: setPreventClose on quit failed: $e');
      }
    }
    await _tray.dispose();
    try {
      await windowManager.destroy();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: window destroy on quit failed: $e');
      }
      exit(0);
    }
  }

  @override
  void onWindowClose() {
    // On Linux destroy() reports another close; it must not hide to tray.
    if (_windowCloseInProgress || _quitting) return;
    _windowCloseInProgress = true;
    unawaited(_handleWindowClose());
  }

  bool _windowCloseInProgress = false;

  Future<void> _handleWindowClose() async {
    if (widget.settings.minimizeToTray && TrayService.isSupported) {
      try {
        await _tray.hideToTray();
      } finally {
        _windowCloseInProgress = false;
      }
      return;
    }
    await _quit();
  }

  Future<void> _syncKeyboardState() async {
    try {
      await HardwareKeyboard.instance.syncKeyboardState();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: syncKeyboardState failed: $e');
      }
    }
  }

  @override
  void onWindowFocus() {
    unawaited(_syncKeyboardState());
    unawaited(widget.settings.refreshFromDisk());
    if (Platform.isWindows && _isEffectiveBlurEnabled(widget.settings)) {
      unawaited(_applyWindowVisualSettings(fromFocus: true));
    }
  }

  @override
  void didChangePlatformBrightness() {
    if (widget.settings.themeMode == ThemeMode.system) {
      setState(() {});
      unawaited(_applyWindowVisualSettings());
    }
  }

  bool _isDarkMode() {
    final mode = widget.settings.themeMode;
    if (mode == ThemeMode.dark) return true;
    if (mode == ThemeMode.light) return false;
    return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.dark;
  }

  Future<bool> _isMaximizedOrFullScreen() async {
    try {
      return await windowManager.isMaximized() ||
          await windowManager.isFullScreen();
    } catch (_) {
      return false;
    }
  }

  Future<void> _applyWindowVisualSettings({bool fromFocus = false}) async {
    if (!mounted) return;
    if (!fromFocus) _pendingWindowNudge = true;
    if (_applyingWindowVisuals) {
      _pendingWindowVisuals = true;
      return;
    }
    _applyingWindowVisuals = true;
    do {
      _pendingWindowVisuals = false;
      final nudge = _pendingWindowNudge;
      _pendingWindowNudge = false;
      final s = widget.settings;
      final blurEnabled = _isEffectiveBlurEnabled(s);
      final bypassNativeOpacity = _shouldBypassNativeOpacity(blurEnabled);
      final effectiveOpacity = _windowOpacityAllowed(s) ? s.windowOpacity : 1.0;

      try {
        if (bypassNativeOpacity) {
          // window_manager.setOpacity enables WS_EX_LAYERED on Windows and alters
          // alphaValue on macOS / gtk opacity on Linux; all of which flatten or
          // fight native blur/vibrancy/compositor blur.
          if (Platform.isWindows) {
            await _clearWindowsLayeredStyle();
          } else {
            // Reset any prior opacity fade so the transparent/blur path is clean.
            await windowManager.setOpacity(1.0);
          }
          await windowManager.setIgnoreMouseEvents(false);
        } else {
          await windowManager.setOpacity(effectiveOpacity);
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: window opacity apply failed: $e');
        }
      }

      try {
        if (Platform.isMacOS) {
          try {
            await Window.setWindowBackgroundColorToClear();
            await Window.makeTitlebarTransparent();
            await Window.enableFullSizeContentView();
            await Window.hideTitle();
          } catch (e) {
            if (kDebugMode) {
              debugPrint('Dacx: macOS titlebar visuals apply failed: $e');
            }
          }
        }

        if (blurEnabled) {
          final strength = s.windowBlurStrength;
          if (Platform.isWindows) {
            final dark = _isDarkMode();
            // Ensure layered style is gone immediately before DWM effect apply.
            await _clearWindowsLayeredStyle();
            if (strength < 0.12) {
              await Window.setEffect(
                effect: WindowEffect.disabled,
                color: Colors.transparent,
                dark: dark,
              );
            } else {
              // Tint alpha: stronger glass → more see-through acrylic tint.
              final alpha = (200 - (strength * 110)).round().clamp(70, 200);
              // Prefer acrylic (true blur-behind). On Win11 22523+ the plugin
              // maps this to DWMSBT_TRANSIENTWINDOW; older builds use
              // ACCENT_ENABLE_ACRYLICBLURBEHIND.
              await Window.setEffect(
                effect: WindowEffect.acrylic,
                color: dark
                    ? Color.fromARGB(alpha, 24, 30, 37)
                    : Color.fromARGB(alpha, 245, 248, 252),
                dark: dark,
              );
            }
            // Size nudge forces DWM to recomposite after style/effect change.
            try {
              if (nudge && !await _isMaximizedOrFullScreen()) {
                final size = await windowManager.getSize();
                await windowManager.setSize(Size(size.width + 1, size.height));
                await windowManager.setSize(size);
              }
            } catch (e) {
              if (kDebugMode) {
                debugPrint('Dacx: window redraw nudge failed: $e');
              }
            }
          } else if (Platform.isMacOS) {
            await _applyMacOSBlur(strength: strength);
          } else if (Platform.isLinux) {
            // Linux has no GTK blur API; only transparency. Compositor
            // (KWin forceblur, etc.) blurs the transparent regions.
            await Window.setEffect(
              effect: WindowEffect.transparent,
              color: Colors.transparent,
              dark: _isDarkMode(),
            );
          } else {
            await Window.setEffect(
              effect: WindowEffect.disabled,
              color: Colors.transparent,
              dark: _isDarkMode(),
            );
          }
        } else {
          await Window.setEffect(
            effect: WindowEffect.disabled,
            color: Colors.transparent,
            dark: _isDarkMode(),
          );
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: window blur effect apply failed: $e');
        }
      }
      if (widget.debugLog.isEnabled) {
        widget.debugLog.logLazy(
          category: DebugLogCategory.system,
          event: 'window_visuals_applied',
          detailsBuilder: () => {
            'experimental_enabled': s.experimentalFeaturesEnabled,
            'blur_enabled': blurEnabled,
            'bypass_native_opacity': bypassNativeOpacity,
            'effective_opacity': effectiveOpacity.toStringAsFixed(3),
            'blur_strength': s.windowBlurStrength.toStringAsFixed(3),
          },
        );
      }
    } while (_pendingWindowVisuals && mounted);
    _applyingWindowVisuals = false;
  }

  // ── WindowListener ───────────────────────────────────────

  @override
  void onWindowResize() => _scheduleGeometrySave();

  @override
  void onWindowResized() => _scheduleGeometrySave();

  @override
  void onWindowMaximize() => _scheduleGeometrySave();

  @override
  void onWindowUnmaximize() => _scheduleGeometrySave();

  @override
  void onWindowMove() => _scheduleGeometrySave();

  @override
  void onWindowMoved() => _scheduleGeometrySave();

  void _onCompactModeChanged(bool compact) {
    _inMiniPlayer = compact;
  }

  void _scheduleGeometrySave() {
    _geometrySaveDebounce?.cancel();
    _geometrySaveDebounce = Timer(const Duration(milliseconds: 180), () {
      unawaited(_saveGeometry());
    });
  }

  Future<void> _saveGeometry() async {
    final settings = widget.settings;
    if (!settings.rememberWindow || _inMiniPlayer) return;
    final bool fullscreen;
    final bool minimized;
    final bool maximized;
    try {
      fullscreen = await windowManager.isFullScreen();
      minimized = await windowManager.isMinimized();
      maximized = await windowManager.isMaximized();
    } catch (_) {
      return;
    }
    if (fullscreen || minimized) return;
    if (maximized) {
      settings.windowMaximized = true;
      return;
    }
    final size = await windowManager.getSize();
    final pos = await windowManager.getPosition();
    settings.saveWindowSize(size);
    settings.saveWindowPosition(pos);
    settings.windowMaximized = false;
  }

  @override
  Widget build(BuildContext context) {
    widget.onMaterialAppBuild?.call();
    final shell = _shell;
    final inputs = shell.theme;
    final blurEnabled = inputs.blurEnabled;
    final themes = _cachedThemeInputs == inputs && _cachedThemes != null
        ? _cachedThemes!
        : (_cachedThemes = _buildThemes(inputs));
    _cachedThemeInputs = inputs;

    return MaterialApp(
      navigatorKey: _navigatorKey,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      scrollBehavior: const _NoBounceScrollBehavior(),
      themeMode: shell.themeMode,
      theme: themes.light,
      darkTheme: themes.dark,
      // Critical for macOS/Windows/Linux blur: Flutter's Metal/OpenGL
      // surface starts opaque. Without BlendMode.clear, semi-transparent
      // widgets composite onto that opaque buffer (looks solid dark) and
      // never reveal the NSVisualEffectView / acrylic behind.
      // Pattern from macos_window_utils official example.
      builder: (context, child) {
        if (!_trayLabelsSynced && TrayService.isSupported) {
          _trayLabelsSynced = true;
          final l10n = AppLocalizations.of(context);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            unawaited(_syncMinimizeToTray(l10n: l10n));
          });
        }
        Widget content = _MacInstallLocationWarning(
          debugLog: widget.debugLog,
          navigatorKey: _navigatorKey,
          shouldWarn: widget.shouldWarnForInstallLocation,
          child: child ?? const SizedBox.shrink(),
        );
        if (blurEnabled) {
          content = DecoratedBox(
            decoration: const BoxDecoration(
              color: Color(0xFF000000),
              backgroundBlendMode: BlendMode.clear,
            ),
            child: content,
          );
        }
        return content;
      },
      home: ListenableBuilder(
        listenable: widget.settings,
        builder: (context, _) =>
            widget.homeBuilder?.call(context, widget.settings) ??
            widget.playerHomeBuilder?.call(
              context,
              widget.settings,
              _onCompactModeChanged,
            ) ??
            PlayerScreen(
              settings: widget.settings,
              debugLog: widget.debugLog,
              updateService: widget.updateService,
              initialFile: widget.initialFile,
              initialQueueFiles: widget.initialQueueFiles,
              onQuitRequest: _quit,
              onCompactModeChanged: _onCompactModeChanged,
              playerRemote: _playerRemote,
            ),
      ),
    );
  }

  _ThemeBundle _buildThemes(_ThemeInputs inputs) {
    ThemeData themeFor(Brightness brightness) {
      final scheme = ColorScheme.fromSeed(
        seedColor: inputs.seed,
        brightness: brightness,
      );
      final visuals = WindowVisuals.fromScheme(
        scheme,
        blurEnabled: inputs.blurEnabled,
        blurStrength: inputs.blurStrength,
        uiOpacity: inputs.blurUiOpacity,
      );
      return _themeFor(scheme, visuals, inputs);
    }

    return _ThemeBundle(
      light: themeFor(Brightness.light),
      dark: themeFor(Brightness.dark),
    );
  }

  ThemeData _themeFor(
    ColorScheme scheme,
    WindowVisuals visuals,
    _ThemeInputs inputs,
  ) {
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      brightness: scheme.brightness,
      scaffoldBackgroundColor: inputs.blurEnabled
          ? Colors.transparent
          : visuals.windowBottomColor,
      canvasColor: visuals.panelTopColor,
      dividerColor: visuals.dividerColor,
      popupMenuTheme: PopupMenuThemeData(
        color: visuals.panelTopColor.withValues(alpha: inputs.popupAlpha),
        surfaceTintColor: Colors.transparent,
        elevation: inputs.blurEnabled
            ? (4.0 * (1.0 - inputs.blurStrength)).clamp(1.0, 4.0)
            : 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: visuals.panelBorderColor),
        ),
      ),
      cardTheme: inputs.blurEnabled
          ? CardThemeData(
              color: visuals.panelTopColor.withValues(alpha: 0.92),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: visuals.panelBorderColor),
              ),
            )
          : null,
      snackBarTheme: const SnackBarThemeData(showCloseIcon: true),
      extensions: [visuals],
    );
  }
}
