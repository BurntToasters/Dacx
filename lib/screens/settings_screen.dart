import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/native_licenses.dart';
import '../l10n/app_localizations.dart';
import '../playback/file_picker_path.dart';
import '../playback/playback_speed_policy.dart';
import '../playback/playback_mix_policy.dart';
import '../services/debug_log_service.dart';
import '../services/hardware_acceleration_service.dart';
import '../services/player_shortcuts_service.dart';
import '../services/settings_service.dart';
import '../services/bookmark_service.dart';
import '../services/windows_shell_service.dart';
import '../theme/emphasis_colors.dart';
import '../theme/glass_decorations.dart';
import '../theme/window_visuals.dart';
import '../services/update_service.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/custom_title_bar.dart';
import '../widgets/debug_log_panel.dart';
import '../widgets/manual_update_check.dart';
import '../widgets/settings_row.dart';
import '../widgets/update_progress_dialog.dart';

part 'settings/settings_playback_tiles.dart';
part 'settings/settings_appearance_tiles.dart';
part 'settings/settings_experimental_tiles.dart';
part 'settings/settings_screen_widgets.dart';

class SettingsScreen extends StatefulWidget {
  final SettingsService settings;
  final DebugLogService debugLog;
  final UpdateService updateService;
  final VoidCallback? onEditKeybinds;

  const SettingsScreen({
    super.key,
    required this.settings,
    required this.debugLog,
    required this.updateService,
    this.onEditKeybinds,
  });

  static const double _maxContentWidth = 760;

  /// Writes the Windows Jump List. Tests swap it to observe the empty write.
  @visibleForTesting
  static Future<void> Function(List<String> paths) jumpListWriter =
      WindowsShellService.updateJumpList;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SettingsService get _s => widget.settings;
  static final Uri _helpFaqUri = Uri.parse(
    'https://help.rosie.run/dacx/en-us/faq',
  );
  static final Uri _supportProjectUri = Uri.parse('https://rosie.run/support');
  UpdateService get _updateService => widget.updateService;
  bool _contentVisible = false;
  bool _isDisposed = false;
  String? _appVersion;

  @override
  void dispose() {
    widget.settings.removeListener(_onSettingsChanged);
    _isDisposed = true;
    super.dispose();
  }

  void _onSettingsChanged() {
    if (!mounted || _isDisposed) return;
    setState(() {});
  }

  void _setState(VoidCallback fn) => setState(fn);

  void _log(
    String event, {
    DebugLogCategory category = DebugLogCategory.settings,
    String? message,
    Map<String, Object?> Function()? detailsBuilder,
    DebugSeverity severity = DebugSeverity.info,
  }) {
    if (!widget.debugLog.isEnabled) return;
    widget.debugLog.logLazy(
      category: category,
      event: event,
      messageBuilder: message == null ? null : () => message,
      detailsBuilder: detailsBuilder,
      severity: severity,
    );
  }

  @override
  void initState() {
    super.initState();
    _log('settings_screen_init', category: DebugLogCategory.ui);
    widget.settings.addListener(_onSettingsChanged);
    unawaited(
      UpdateService.currentVersionFromPlatform().then((version) {
        if (!mounted || _isDisposed) return;
        setState(() => _appVersion = version);
      }),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isDisposed) return;
      setState(() => _contentVisible = true);
    });
  }

  void _popSettings() {
    _log('settings_back_pressed', category: DebugLogCategory.ui);
    Navigator.of(context).maybePop();
  }

  /// Keeps the Jump List and stored errors in step with the cleared lists.
  void _clearShellLists() {
    unawaited(SettingsScreen.jumpListWriter(const []));
    widget.debugLog.clearStoredErrors();
  }

  /// Side inset that caps the settings content at [SettingsScreen._maxContentWidth].
  static double _contentInset(double width) {
    final extra = width - SettingsScreen._maxContentWidth;
    return extra > 0 ? extra / 2 : 0;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final visuals = context.windowVisuals;
    final isDesktopCustomChrome = Platform.isMacOS || Platform.isWindows;
    final l10n = AppLocalizations.of(context);
    final contentInset = _contentInset(MediaQuery.sizeOf(context).width);
    final newWindowHint = PlayerShortcutsService.displayHint(
      _s,
      PlayerShortcutAction.newWindow,
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _popSettings,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: isDesktopCustomChrome
              ? null
              : AppBar(title: Text(l10n.settingsTitle)),
          body: GlassOverlayBackground(
            child: Column(
              children: [
                if (isDesktopCustomChrome) const CustomTitleBar(),
                if (isDesktopCustomChrome) _desktopHeader(context),
                Expanded(
                  child: DecoratedBox(
                    decoration: visuals.overlayDecoration(),
                    child: Material(
                      color: Colors.transparent,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 210),
                        curve: Curves.easeOutCubic,
                        opacity: _contentVisible ? 1 : 0,
                        child: AnimatedSlide(
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                          offset: _contentVisible
                              ? Offset.zero
                              : const Offset(0, 0.02),
                          child: ListView(
                            padding: EdgeInsets.symmetric(
                              vertical: 8,
                              horizontal: contentInset,
                            ),
                            children: [
                              _helpFaqTile(),
                              _supportProjectTile(),
                              if (Platform.isLinux &&
                                  (Platform.environment['FLATPAK_ID'] ?? '')
                                      .isNotEmpty)
                                ListTile(
                                  leading: const Icon(Icons.info_outline),
                                  title: Text(l10n.flatpakSandboxHint),
                                  dense: true,
                                ),
                              const Divider(),
                              _sectionHeader(l10n.settingsSectionPlayback),
                              _speedTile(),
                              _loopModeTile(),
                              SwitchListTile(
                                title: Text(l10n.settingsAutoPlay),
                                value: _s.autoPlay,
                                onChanged: (v) => setState(() {
                                  _s.autoPlay = v;
                                  _log(
                                    'auto_play_changed',
                                    detailsBuilder: () => {'value': v},
                                  );
                                }),
                              ),
                              SwitchListTile(
                                title: Text(l10n.settingsResumePlayback),
                                subtitle: Text(l10n.settingsResumeSubtitle),
                                value: _s.resumePlaybackEnabled,
                                onChanged: (v) => setState(
                                  () => _s.resumePlaybackEnabled = v,
                                ),
                              ),
                              SwitchListTile(
                                title: Text(l10n.settingsOnScreenDisplay),
                                subtitle: Text(l10n.settingsOsdSubtitle),
                                value: _s.osdEnabled,
                                onChanged: (v) =>
                                    setState(() => _s.osdEnabled = v),
                              ),
                              _screenshotDirTile(),
                              _screenshotFormatTile(),
                              SwitchListTile(
                                title: Text(l10n.settingsSeekPreview),
                                subtitle: Text(
                                  l10n.settingsSeekPreviewSubtitle,
                                ),
                                value: _s.seekPreviewEnabled,
                                onChanged: (v) =>
                                    setState(() => _s.seekPreviewEnabled = v),
                              ),
                              SwitchListTile(
                                title: Text(l10n.settingsAdvancedPlaybackTools),
                                subtitle: Text(
                                  l10n.settingsAdvancedPlaybackToolsSubtitle,
                                ),
                                value: _s.advancedPlaybackToolsEnabled,
                                onChanged: (v) => setState(
                                  () => _s.advancedPlaybackToolsEnabled = v,
                                ),
                              ),
                              SwitchListTile(
                                title: Text(l10n.settingsMediaSession),
                                subtitle: Text(
                                  l10n.settingsMediaSessionSubtitle,
                                ),
                                value: _s.mediaSessionEnabled,
                                onChanged: (v) =>
                                    setState(() => _s.mediaSessionEnabled = v),
                              ),
                              _hwDecTile(),
                              const Divider(),
                              _sectionHeader(l10n.settingsSectionAppearance),
                              _themeModeTile(),
                              _accentColorTile(colorScheme),
                              if (Platform.isWindows || Platform.isMacOS) ...[
                                _windowOpacityTile(),
                                _windowBlurTile(),
                                _windowBlurStrengthTile(),
                              ],
                              SwitchListTile(
                                title: Text(l10n.settingsAlwaysOnTop),
                                value: _s.alwaysOnTop,
                                onChanged: (v) => setState(() {
                                  _s.alwaysOnTop = v;
                                  _log(
                                    'always_on_top_changed',
                                    detailsBuilder: () => {'value': v},
                                  );
                                }),
                              ),
                              if (Platform.isWindows ||
                                  Platform.isMacOS ||
                                  Platform.isLinux)
                                SwitchListTile(
                                  title: Text(l10n.settingsMinimizeToTray),
                                  subtitle: Text(
                                    l10n.settingsMinimizeToTraySubtitle,
                                  ),
                                  value: _s.minimizeToTray,
                                  onChanged: (v) => setState(() {
                                    _s.minimizeToTray = v;
                                    _log(
                                      'minimize_to_tray_changed',
                                      detailsBuilder: () => {'value': v},
                                    );
                                  }),
                                ),
                              SwitchListTile(
                                title: Text(l10n.settingsRememberWindow),
                                value: _s.rememberWindow,
                                onChanged: (v) => setState(() {
                                  _s.rememberWindow = v;
                                  _log(
                                    'remember_window_changed',
                                    detailsBuilder: () => {'value': v},
                                  );
                                }),
                              ),
                              SwitchListTile(
                                title: Text(l10n.settingsAllowMultipleWindows),
                                subtitle: Text(
                                  newWindowHint == null
                                      ? l10n.settingsAllowMultipleWindowsSubtitleNoShortcut
                                      : l10n.settingsAllowMultipleWindowsSubtitleWithShortcut(
                                          newWindowHint,
                                        ),
                                ),
                                value: _s.allowMultipleInstances,
                                onChanged: (v) => setState(() {
                                  _s.allowMultipleInstances = v;
                                  _log(
                                    'allow_multiple_instances_changed',
                                    detailsBuilder: () => {'value': v},
                                  );
                                }),
                              ),
                              const Divider(),
                              _sectionHeader(l10n.settingsSectionGeneral),
                              SwitchListTile(
                                title: Text(
                                  l10n.settingsCheckForUpdatesOnLaunch,
                                ),
                                value: _s.updateCheckEnabled,
                                onChanged: (v) => setState(() {
                                  _s.updateCheckEnabled = v;
                                  _log(
                                    'update_check_on_launch_changed',
                                    category: DebugLogCategory.update,
                                    detailsBuilder: () => {'value': v},
                                  );
                                }),
                              ),
                              _updateChannelTile(),
                              _checkForUpdatesTile(),
                              _recentFilesTile(),
                              _keyboardShortcutsTile(),
                              const Divider(),
                              _sectionHeader(l10n.settingsSectionExperimental),
                              _experimentalTile(_experimentalFeaturesTile()),
                              if (_s.experimentalFeaturesEnabled) ...[
                                if (Platform.isLinux) ...[
                                  _experimentalTile(_linuxCompositorBlurTile()),
                                  _experimentalTile(_windowOpacityTile()),
                                  _experimentalTile(_windowBlurTile()),
                                  _experimentalTile(_windowBlurStrengthTile()),
                                ],
                                if (PlaybackMixPolicy.userFacingEnabled)
                                  _experimentalTile(_multiAudioMixTile()),
                              ],
                              if (_s.debugModeEnabled) ...[
                                const Divider(),
                                _sectionHeader(l10n.settingsSectionDebug),
                                _debugLogPanel(),
                              ],
                              const Divider(),
                              _resetTile(),
                              const Divider(),
                              _licensesTile(),
                              _aboutTile(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopHeader(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return GlassChrome(
      child: SizedBox(
        height: 48,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: l10n.settingsBack,
                onPressed: _popSettings,
              ),
              Expanded(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      l10n.settingsTitle,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 48),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall
            ?.copyWith(color: Theme.of(context).colorScheme.primary),
      ),
    );
  }

  Widget _screenshotDirTile() {
    final l10n = AppLocalizations.of(context);
    final dir = _s.screenshotDir;
    return SettingsRow(
      title: Text(l10n.settingsScreenshotDir),
      subtitle: Text(
        dir ?? l10n.settingsScreenshotDirSubtitle,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      control: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextButton(
            onPressed: () async {
              final pickedUri = await FilePicker.pickDirectory(
                dialogTitle: l10n.settingsChooseScreenshotDir,
                windowsOptions: const WindowsOptions(lockParentWindow: true),
                linuxOptions: const LinuxOptions(lockParentWindow: true),
              );
              final picked = FilePickerPath.fromDirectoryUri(pickedUri);
              if (picked == null || !mounted) return;
              final bookmark = await BookmarkService.createBookmark(picked);
              if (bookmark != null && bookmark.isNotEmpty) {
                _s.setFileBookmark(picked, bookmark);
              }
              if (!mounted) {
                _s.screenshotDir = picked;
                return;
              }
              setState(() {
                _s.screenshotDir = picked;
                _log(
                  'screenshot_dir_changed',
                  detailsBuilder: () => {'value': picked},
                );
              });
            },
            child: Text(l10n.settingsChooseScreenshotDir),
          ),
          TextButton(
            onPressed: dir == null
                ? null
                : () => setState(() {
                    _s.screenshotDir = null;
                    _log('screenshot_dir_reset');
                  }),
            child: Text(l10n.settingsResetScreenshotDir),
          ),
        ],
      ),
    );
  }

  Widget _debugLogPanel() => DebugLogPanel(debugLog: widget.debugLog);

  Widget _recentFilesTile() {
    final l10n = AppLocalizations.of(context);
    final count = _s.recentFiles.length;
    return SettingsRow(
      title: Text(l10n.settingsRecentFiles),
      subtitle: Text(l10n.settingsRecentFilesCount(count)),
      control: TextButton(
        onPressed: count > 0
            ? () {
                setState(() {
                  _s.clearRecentFiles();
                  _log('recent_files_cleared');
                });
                _clearShellLists();
              }
            : null,
        child: Text(l10n.actionClear),
      ),
    );
  }

  bool _checkingUpdate = false;

  Widget _updateChannelTile() {
    final l10n = AppLocalizations.of(context);
    return SettingsRow(
      title: Text(l10n.settingsUpdateChannel),
      subtitle: Text(l10n.settingsUpdateChannelSubtitle),
      control: SegmentedButton<UpdateChannel>(
        segments: [
          ButtonSegment(
            value: UpdateChannel.auto,
            label: Text(l10n.settingsUpdateChannelAuto),
          ),
          ButtonSegment(
            value: UpdateChannel.stable,
            label: Text(l10n.settingsUpdateChannelStable),
          ),
          ButtonSegment(
            value: UpdateChannel.beta,
            label: Text(l10n.settingsUpdateChannelBeta),
          ),
        ],
        selected: {_s.updateChannel},
        onSelectionChanged: (s) => setState(() {
          _s.updateChannel = s.first;
          _s.lastUpdateCheck = 0;
          _log(
            'update_channel_changed',
            category: DebugLogCategory.update,
            detailsBuilder: () => {'value': s.first.name},
          );
        }),
      ),
    );
  }

  Widget _checkForUpdatesTile() {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsRow(
          title: Text(l10n.settingsCheckForUpdates),
          control: _checkingUpdate
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : FilledButton.tonal(
                  onPressed: _doCheckForUpdate,
                  child: Text(l10n.settingsCheckNow),
                ),
        ),
        if (Platform.isLinux)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '${l10n.settingsLinuxUpdateHint} ${linuxUpdateGuidance(l10n)}',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.textMuted),
            ),
          ),
      ],
    );
  }

  Future<void> _doCheckForUpdate() async {
    setState(() => _checkingUpdate = true);
    try {
      await runManualUpdateCheck(
        context: context,
        updateService: _updateService,
        settings: _s,
        debugLog: widget.debugLog,
        onLog: (event, {message, severity}) {
          _log(
            event,
            category: DebugLogCategory.update,
            message: message,
            severity: severity ?? DebugSeverity.info,
          );
        },
      );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Widget _keyboardShortcutsTile() {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      title: Text(l10n.settingsKeyboardShortcuts),
      leading: const Icon(Icons.keyboard),
      subtitle: Text(l10n.settingsKeyboardShortcutsSubtitle),
      onTap: () {
        _log('keyboard_shortcuts_opened', category: DebugLogCategory.ui);
        final edit = widget.onEditKeybinds;
        if (edit != null) {
          edit();
          return;
        }
        // Fallback if opened without a host (tests): show tip only.
        showDialog<void>(
          context: context,
          builder: (dialogContext) {
            final dialogL10n = AppLocalizations.of(dialogContext);
            return AlertDialog(
              title: Text(dialogL10n.settingsKeyboardShortcuts),
              content: Text(dialogL10n.keybindsTip),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(dialogL10n.actionClose),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _helpFaqTile() {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      title: Text(l10n.settingsHelp),
      leading: const Icon(Icons.help_outline),
      trailing: const Icon(Icons.open_in_new),
      onTap: () => _openExternalLink(
        uri: _helpFaqUri,
        requestedEvent: 'open_faq_requested',
        launchedEvent: 'open_faq_launched',
        failedEvent: 'open_faq_failed',
      ),
    );
  }

  Widget _supportProjectTile() {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      title: Text(l10n.settingsSupportProject),
      leading: const Icon(Icons.favorite_border),
      trailing: const Icon(Icons.open_in_new),
      onTap: () => _openExternalLink(
        uri: _supportProjectUri,
        requestedEvent: 'open_support_requested',
        launchedEvent: 'open_support_launched',
        failedEvent: 'open_support_failed',
      ),
    );
  }

  Future<void> _openExternalLink({
    required Uri uri,
    required String requestedEvent,
    required String launchedEvent,
    required String failedEvent,
  }) async {
    _log(
      requestedEvent,
      category: DebugLogCategory.ui,
      detailsBuilder: () => {'url': uri.toString()},
    );

    try {
      final canLaunch = await canLaunchUrl(uri);
      if (canLaunch) {
        final launched = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        if (launched) {
          _log(
            launchedEvent,
            category: DebugLogCategory.ui,
            detailsBuilder: () => {'url': uri.toString()},
          );
        } else {
          _log(
            failedEvent,
            category: DebugLogCategory.ui,
            severity: DebugSeverity.warn,
            detailsBuilder: () => {'url': uri.toString()},
          );
        }
        return;
      }
    } catch (e) {
      _log(
        failedEvent,
        category: DebugLogCategory.ui,
        severity: DebugSeverity.warn,
        message: e.toString(),
        detailsBuilder: () => {'url': uri.toString()},
      );
      return;
    }

    _log(
      failedEvent,
      category: DebugLogCategory.ui,
      severity: DebugSeverity.warn,
      detailsBuilder: () => {'url': uri.toString()},
    );
  }

  Widget _resetTile() {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      title: Text(l10n.settingsResetDefaults),
      leading: const Icon(Icons.restore),
      onTap: () async {
        _log('reset_settings_prompt_opened');
        final confirm = await showDialog<bool>(
          context: context,
          builder: (dialogContext) {
            final dialogL10n = AppLocalizations.of(dialogContext);
            return AlertDialog(
              title: Text(dialogL10n.settingsResetTitle),
              content: Text(dialogL10n.settingsResetConfirm),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: Text(dialogL10n.actionCancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: Text(dialogL10n.actionReset),
                ),
              ],
            );
          },
        );
        if (confirm == true) {
          _log('reset_settings_confirmed');
          try {
            await _s.resetAll();
          } catch (e) {
            _log(
              'reset_settings_failed',
              message: e.toString(),
              severity: DebugSeverity.error,
            );
            if (!mounted) return;
            showAppSnackBar(context, l10n.snackSettingsResetFailed);
            return;
          }
          _clearShellLists();
          if (mounted) {
            setState(() {});
            showAppSnackBar(context, l10n.snackSettingsReset);
          }
        } else {
          _log('reset_settings_cancelled');
        }
      },
    );
  }

  Widget _licensesTile() {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      title: Text(l10n.settingsOpenSourceLicenses),
      leading: const Icon(Icons.description_outlined),
      onTap: _openLicenses,
    );
  }

  void _openLicenses() {
    _log('licenses_opened', category: DebugLogCategory.ui);
    registerNativeLicenses();
    final l10n = AppLocalizations.of(context);
    final base = Theme.of(context);
    final colorScheme = base.colorScheme;
    final opaqueSurface = colorScheme.surface;

    final licenseTheme = base.copyWith(
      scaffoldBackgroundColor: opaqueSurface,
      canvasColor: opaqueSurface,
      cardColor: opaqueSurface,
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: opaqueSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leadingWidth: Platform.isMacOS ? 144 : base.appBarTheme.leadingWidth,
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          fixedSize: Platform.isMacOS ? const Size(120, 48) : null,
          alignment: Platform.isMacOS
              ? Alignment.centerRight
              : Alignment.center,
          padding: Platform.isMacOS ? EdgeInsets.zero : null,
          shape: Platform.isMacOS
              ? const _OffsetCircleBorder(72.0)
              : const CircleBorder(),
        ),
      ),
    );

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Theme(
          data: licenseTheme,
          child: _LicenseEscapeScope(
            child: LicensePage(
              applicationName: 'Dacx',
              applicationLegalese: l10n.aboutLegalese,
            ),
          ),
        ),
      ),
    );
  }

  Widget _aboutTile() {
    final l10n = AppLocalizations.of(context);
    final version = _appVersion ?? '...';
    return ListTile(
      title: GestureDetector(
        onTap: _promptToggleDebugMode,
        behavior: HitTestBehavior.opaque,
        child: Text(l10n.settingsAboutDacx),
      ),
      subtitle: Text(l10n.settingsAboutVersion(version)),
      trailing: IconButton(
        icon: const Icon(Icons.open_in_new),
        tooltip: l10n.settingsViewOnGitHub,
        onPressed: () async {
          final uri = Uri.parse('https://github.com/BurntToasters/Dacx');
          _log(
            'open_github_requested',
            category: DebugLogCategory.ui,
            detailsBuilder: () => {'url': uri.toString()},
          );
          if (await canLaunchUrl(uri)) {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
            _log(
              'open_github_launched',
              category: DebugLogCategory.ui,
              detailsBuilder: () => {'url': uri.toString()},
            );
          } else {
            _log(
              'open_github_failed',
              category: DebugLogCategory.ui,
              severity: DebugSeverity.warn,
              detailsBuilder: () => {'url': uri.toString()},
            );
          }
        },
      ),
    );
  }

  Future<void> _promptToggleDebugMode() async {
    final l10n = AppLocalizations.of(context);
    final currentlyEnabled = _s.debugModeEnabled;
    final actionLabel = currentlyEnabled
        ? l10n.settingsActionDisable
        : l10n.settingsActionEnable;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final dialogL10n = AppLocalizations.of(dialogContext);
        return AlertDialog(
          title: Text(dialogL10n.settingsDebugModeTitle(actionLabel)),
          content: Text(
            currentlyEnabled
                ? dialogL10n.settingsDebugModeDisablePrompt
                : dialogL10n.settingsDebugModeEnablePrompt,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(dialogL10n.actionCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(actionLabel),
            ),
          ],
        );
      },
    );

    if (confirm != true || !mounted) {
      _log('debug_mode_toggle_cancelled', category: DebugLogCategory.system);
      return;
    }
    if (currentlyEnabled) {
      _log(
        'debug_mode_toggled',
        category: DebugLogCategory.system,
        detailsBuilder: () => {'enabled': false},
      );
    }
    setState(() => _s.debugModeEnabled = !currentlyEnabled);
    if (_s.debugModeEnabled) {
      _log(
        'debug_mode_toggled',
        category: DebugLogCategory.system,
        detailsBuilder: () => {'enabled': true},
      );
    }
    showAppSnackBar(
      context,
      _s.debugModeEnabled
          ? l10n.snackDebugModeEnabled
          : l10n.snackDebugModeDisabled,
    );
  }
}

/// Escape goes back one licences level: package detail, then the list, then Settings.
class _LicenseEscapeScope extends StatelessWidget {
  const _LicenseEscapeScope({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          _popLicenseLevel(context);
        },
      },
      child: Focus(autofocus: true, child: child),
    );
  }
}

void _popLicenseLevel(BuildContext context) {
  NavigatorState? nested;
  void visit(Element element) {
    if (nested != null) return;
    if (element.widget is Navigator) {
      nested = (element as StatefulElement).state as NavigatorState;
      return;
    }
    element.visitChildren(visit);
  }

  context.visitChildElements(visit);
  final inner = nested;
  if (inner != null && inner.canPop()) {
    inner.pop();
    return;
  }
  Navigator.of(context).maybePop();
}
