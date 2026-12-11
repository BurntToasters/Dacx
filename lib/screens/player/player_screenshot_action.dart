import 'dart:async';

import '../../l10n/app_localizations.dart';
import '../../playback/player_controller.dart';
import '../../playback/screenshot_saver.dart';
import '../../services/bookmark_service.dart';
import '../../services/debug_log_service.dart';
import '../../services/player_service.dart';
import '../../services/settings_service.dart';
import 'player_log.dart';
import 'source_load_coordinator.dart';

class PlayerScreenshotAction {
  PlayerScreenshotAction({
    required this.settings,
    required this.playerService,
    required this.player,
    required this.sourceLoad,
    required this.log,
    required this.isMounted,
    required this.l10n,
    required this.showOsd,
    required this.showMessage,
    required this.operationForTesting,
  });

  final SettingsService settings;
  final IPlayerService playerService;
  final PlayerController player;
  final SourceLoadCoordinator sourceLoad;
  final PlayerDebugLog log;
  final bool Function() isMounted;
  final AppLocalizations Function() l10n;
  final void Function(String message) showOsd;
  final void Function(String message) showMessage;
  final Completer<void>? Function() operationForTesting;

  Future<void> take() async {
    final strings = l10n();
    try {
      final source = player.currentSource;
      if (source == null) return;
      final configuredDirectory = settings.screenshotDir;
      String? customDirectory;
      if (configuredDirectory != null) {
        // Resolve the bookmark before checking the directory: macOS denies the
        // raw stat outside a scope. Capture the grant before resolving because
        // the resolver may refresh or prune bookmark state.
        final bookmarked =
            BookmarkService.isSupported &&
            settings.coveringBookmarkKey(configuredDirectory) != null;
        final available = await sourceLoad.directoryExistsWithScope(
          configuredDirectory,
          preserveBookmarkOnFailure: true,
        );
        // A granted custom folder never silently falls back to Pictures. It
        // either resolves and saves there or reports a directory failure.
        if (available || bookmarked) customDirectory = configuredDirectory;
      }
      final saver = ScreenshotSaver(
        capture: (mime) => playerService.screenshot(format: mime),
        resolveScope: (directory) => sourceLoad.resolveBookmarkScope(
          directory,
          preserveBookmarkOnFailure: true,
        ),
        releaseScope: BookmarkService.stop,
      );
      final result = await saver.save(
        source: source,
        format: settings.screenshotFormat,
        customDirectory: customDirectory,
      );
      switch (result.outcome) {
        case ScreenshotSaveOutcome.noFrame:
          showOsd(strings.osdScreenshotFailed);
        case ScreenshotSaveOutcome.directoryUnavailable:
          log(
            'screenshot_dir_create_failed',
            message: result.error.toString(),
            details: {'dir': result.directory},
            severity: DebugSeverity.warn,
          );
          if (isMounted()) {
            showMessage(strings.snackScreenshotDirInaccessible);
          }
          showOsd(strings.osdScreenshotSaveFailed);
        case ScreenshotSaveOutcome.saved:
          showOsd(strings.osdScreenshotSaved);
          log('screenshot_saved', detailsBuilder: () => {'path': result.path});
        case ScreenshotSaveOutcome.writeFailed:
          showOsd(strings.osdScreenshotSaveFailed);
          log(
            'screenshot_save_failed',
            message: result.error.toString(),
            severity: DebugSeverity.warn,
          );
      }
    } finally {
      final done = operationForTesting();
      if (done != null && !done.isCompleted) {
        done.complete();
      }
    }
  }
}
