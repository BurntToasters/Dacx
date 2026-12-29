import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../playback/linux_install_kind.dart';
import '../services/app_exit_hooks.dart';
import '../services/debug_log_service.dart';
import '../services/release_notes_formatter.dart';
import '../services/self_update_service.dart';
import '../services/update_service.dart';
import 'app_snackbar.dart';
import 'dialog_sizing.dart';
import 'update_available_dialog.dart';

/// Package-aware Linux update copy (and generic fallback).
String linuxUpdateGuidance(AppLocalizations l10n) {
  return switch (LinuxInstallDetector.detect()) {
    LinuxInstallKind.flatpak => l10n.linuxUpdateGuidanceFlatpak,
    LinuxInstallKind.appImage => l10n.linuxUpdateGuidanceAppImage,
    LinuxInstallKind.debOrRpm => l10n.linuxUpdateGuidanceDebRpm,
    LinuxInstallKind.portable => l10n.linuxUpdateGuidancePortable,
    LinuxInstallKind.unknown => l10n.linuxUpdateGuidanceGeneric,
  };
}

String unsupportedPlatformUpdateMessage(AppLocalizations l10n) {
  if (Platform.isLinux) {
    return l10n.updateOutcomeUnsupportedPlatformLinux(
      linuxUpdateGuidance(l10n),
    );
  }
  return l10n.updateOutcomeUnsupportedPlatform;
}

/// Snackbar/Settings entry point. On Win/Mac shows the install progress
/// dialog and exits the app on a successful spawn so the helper/watchdog
/// can replace files. On other platforms (or when self-update is
/// unavailable) opens the browser-based manual download page instead.
Future<void> triggerUpdateAction({
  required BuildContext context,
  required UpdateInfo info,
  required UpdateService updateService,
  required String channelName,
  DebugLogService? debugLog,
  @visibleForTesting SelfUpdateService Function()? updateServiceFactory,
  @visibleForTesting bool? selfUpdateSupported,
  @visibleForTesting Future<void> Function()? updateExit,
}) async {
  if (!formatReleaseNotes(info.notes, version: info.version).isEmpty) {
    final proceed = await showUpdateAvailableDialog(
      context: context,
      info: info,
      updateService: updateService,
    );
    if (!proceed || !context.mounted) return;
  }
  final supported = selfUpdateSupported ?? SelfUpdateService.isSupported();
  if (!supported) {
    await updateService.openReleasePage(info.url);
    return;
  }
  if (!context.mounted) return;
  final serviceFactory =
      updateServiceFactory ?? () => SelfUpdateService(debugLog: debugLog);
  final result = await showDialog<SelfUpdateResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => UpdateProgressDialog(
      info: info,
      service: serviceFactory(),
      onManualDownload: () => updateService.openReleasePage(info.url),
    ),
  );
  if (result?.outcome == SelfUpdateOutcome.spawned) {
    // Only the attempt that actually spawned writes the marker. A rejected
    // concurrent request must never overwrite or clear the active marker.
    await UpdatePendingMarker.write(
      targetVersion: info.version,
      channel: channelName,
    );
    final updateExitOverride = updateExit;
    if (updateExitOverride != null) {
      await updateExitOverride();
      return;
    }
    await AppExitHooks.runAll();
    exit(0);
  }
  if (result?.outcome == SelfUpdateOutcome.cancelled && context.mounted) {
    showAppSnackBar(
      context,
      AppLocalizations.of(context).updateOutcomeCancelled,
    );
  }
}

/// Returns the right snackbar action label for the current platform.
String updateActionLabel(AppLocalizations l10n) =>
    SelfUpdateService.isSupported()
    ? l10n.updateActionInstall
    : l10n.updateActionView;

class UpdateProgressDialog extends StatefulWidget {
  const UpdateProgressDialog({
    super.key,
    required this.info,
    required this.service,
    required this.onManualDownload,
    this.cancelSupported,
  });

  /// Tracks update dialogs that must not be covered by an unrelated Settings
  /// route. Settings entry is ignored while any is mounted.
  static int _blockingModalCount = 0;

  static bool get hasActiveBlockingModal => _blockingModalCount > 0;

  final UpdateInfo info;
  final SelfUpdateService service;
  final VoidCallback onManualDownload;
  final bool? cancelSupported;

  @override
  State<UpdateProgressDialog> createState() => _UpdateProgressDialogState();
}

class _UpdateProgressDialogState extends State<UpdateProgressDialog> {
  SelfUpdateProgress? _progress;
  SelfUpdateResult? _result;
  bool _started = false;
  bool _cancelling = false;
  bool _cancelLocked = false;
  bool _completed = false;
  ModalRoute<Object?>? _route;

  @override
  void initState() {
    super.initState();
    UpdateProgressDialog._blockingModalCount++;
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of<Object?>(context);
  }

  @override
  void dispose() {
    if (UpdateProgressDialog._blockingModalCount > 0) {
      UpdateProgressDialog._blockingModalCount--;
    }
    super.dispose();
  }

  /// Completes this dialog's own route exactly once. When another route is
  /// above it (for example Settings opened from global Ctrl+,), popping the
  /// top route would discard the update result. Remove the exact dialog route
  /// instead so the covering route and the result are both preserved.
  void _complete(SelfUpdateResult result) {
    if (_completed) return;
    _completed = true;
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || !route.isActive) return;
    if (route.isCurrent) {
      navigator.pop(result);
      return;
    }
    navigator.removeRoute<Object?>(route, result);
  }

  Future<void> _start() async {
    if (_started) return;
    _started = true;
    final result = await widget.service.applyUpdate(
      widget.info,
      onProgress: (p) {
        if (!mounted) return;
        setState(() => _progress = p);
      },
    );
    if (!mounted) return;
    if (result.outcome == SelfUpdateOutcome.spawned ||
        result.outcome == SelfUpdateOutcome.cancelled) {
      _complete(result);
      return;
    }
    setState(() => _result = result);
  }

  void _cancel() {
    setState(() => _cancelling = true);
    final accepted = widget.service.cancelUpdate();
    if (!accepted && mounted) {
      setState(() {
        _cancelling = false;
        _cancelLocked = true;
      });
    }
  }

  String _formatMb(int bytes) =>
      '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';

  String _outcomeLabel(AppLocalizations l10n, SelfUpdateOutcome o) {
    return switch (o) {
      SelfUpdateOutcome.unsupportedPlatform => unsupportedPlatformUpdateMessage(
        l10n,
      ),
      SelfUpdateOutcome.missingAsset => l10n.updateOutcomeMissingAsset,
      SelfUpdateOutcome.missingChecksums => l10n.updateOutcomeMissingChecksums,
      SelfUpdateOutcome.missingSignature => l10n.updateOutcomeMissingSignature,
      SelfUpdateOutcome.downloadFailed => l10n.updateOutcomeDownloadFailed,
      SelfUpdateOutcome.checksumMismatch => l10n.updateOutcomeChecksumMismatch,
      SelfUpdateOutcome.extractionFailed => l10n.updateOutcomeExtractionFailed,
      SelfUpdateOutcome.signatureInvalid => l10n.updateOutcomeSignatureInvalid,
      SelfUpdateOutcome.bundleIdentifierMismatch =>
        l10n.updateOutcomeBundleIdMismatch,
      SelfUpdateOutcome.versionMismatch => l10n.updateOutcomeVersionMismatch,
      SelfUpdateOutcome.teamIdMismatch => l10n.updateOutcomeTeamIdMismatch,
      SelfUpdateOutcome.gatekeeperRejected =>
        l10n.updateOutcomeGatekeeperRejected,
      SelfUpdateOutcome.notInApplications => l10n.updateErrorNotInApplications,
      SelfUpdateOutcome.spawnFailed => l10n.updateOutcomeSpawnFailed,
      SelfUpdateOutcome.spawned => l10n.updateOutcomeStarted,
      SelfUpdateOutcome.cancelled => l10n.updateOutcomeCancelled,
    };
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    if (result != null) return _buildErrorDialog(context, result);
    return _buildProgressDialog(context);
  }

  Widget _buildProgressDialog(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final progress = _progress;
    final fraction = progress?.fraction;
    final downloaded = progress?.downloadedBytes ?? 0;
    final total = progress?.totalBytes;
    final showVerifying = fraction == 1.0;
    final showCancel =
        (widget.cancelSupported ?? SelfUpdateService.supportsCancel) &&
        !showVerifying &&
        !_cancelLocked;
    final statusText = Platform.isMacOS && progress == null
        ? l10n.updateDialogDownloadingVerifying
        : showVerifying
        ? l10n.updateDialogVerifyingSignature
        : total != null
        ? l10n.updateDialogDownloadingProgress(
            _formatMb(downloaded),
            _formatMb(total),
          )
        : l10n.updateDialogDownloading;

    return PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        insetPadding: dialogInsetPadding(context),
        title: Text(l10n.updateDialogInstallingTitle(widget.info.version)),
        content: SizedBox(
          width: dialogWidth(context, 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(value: fraction),
              const SizedBox(height: 12),
              Text(statusText, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 4),
              Text(
                l10n.updateDialogWillClose,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          if (showCancel)
            TextButton(
              key: const Key('update-cancel-button'),
              onPressed: _cancelling ? null : _cancel,
              child: Text(
                _cancelling ? l10n.updateDialogCancelling : l10n.actionCancel,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildErrorDialog(BuildContext context, SelfUpdateResult result) {
    final l10n = AppLocalizations.of(context);
    final message = result.message;
    return AlertDialog(
      scrollable: true,
      insetPadding: dialogInsetPadding(context),
      title: Text(l10n.updateDialogFailedTitle),
      content: SizedBox(
        width: dialogWidth(context, 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_outcomeLabel(l10n, result.outcome)),
            if (message != null && message.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                breakLongToken(message),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            widget.onManualDownload();
            _complete(result);
          },
          child: Text(l10n.updateDialogDownloadManually),
        ),
        TextButton(
          onPressed: () => _complete(result),
          child: Text(l10n.actionClose),
        ),
      ],
    );
  }
}
