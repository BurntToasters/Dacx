import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography_plus/cryptography_plus.dart' as cryptography;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'allowed_get_redirect.dart';
import 'debug_log_service.dart';
import 'macos_install_location_service.dart';
import 'self_update/windows_update_lease.dart';
import 'trusted_http.dart';
import 'update_trust_config.dart';
import 'update_service.dart';
import 'windows_system_paths.dart';
import 'windows_process_ffi.dart';

part 'self_update/self_update_types.dart';
part 'self_update/update_pending_marker.dart';
part 'self_update/self_update_transfer.dart';
part 'self_update/self_update_windows_verification.dart';

class SelfUpdateService {
  /// Expected Apple Developer Team ID, baked in at build time via
  /// `--dart-define=DACX_APPLE_TEAM_ID=...`. Sourced from APPLE_TEAM_ID in
  /// `.env` by `scripts/flutter-build-macos.js`. Empty means unconfigured;
  /// macOS self-update is disabled in that case (returns
  /// `gatekeeperRejected` with a clear message).
  static const String expectedTeamId = String.fromEnvironment(
    'DACX_APPLE_TEAM_ID',
    defaultValue: '',
  );
  static const String expectedWindowsSignerThumbprint = String.fromEnvironment(
    'DACX_WINDOWS_SIGNER_THUMBPRINT',
    defaultValue: '',
  );
  static const String expectedWindowsSignerPublisher = String.fromEnvironment(
    'DACX_WINDOWS_SIGNER_PUBLISHER',
    defaultValue: '',
  );
  static const String _macInstallPath = '/Applications/Dacx.app';
  static const String _windowsManifestName =
      'Dacx-update-manifest-Windows-x64.json';
  static const String _windowsManifestSignatureName =
      'Dacx-update-manifest-Windows-x64.json.sig';

  static const Set<String> _allowedHosts = {
    'github.com',
    'www.github.com',
    'objects.githubusercontent.com',
  };
  static const int _maxDownloadRedirects = 5;
  static const Duration _staleUpdateArtifactMaxAge = Duration(hours: 24);

  /// Returned when another process or service object already owns the
  /// Windows update-directory lease.
  static const String updateInProgressMessage =
      'An update is already in progress.';

  /// Marker inside a private attempt directory indicating that the helper
  /// handoff was started. Cache cleanup never deletes a marked directory,
  /// because the helper may still own its MSI and staged helper copy.
  static const String windowsUpdateHandoffMarkerName = 'update_handoff.json';

  bool _installInFlight = false;
  SelfUpdateCancelToken? _activeCancel;

  static bool get supportsCancel => Platform.isWindows;

  bool cancelUpdate() {
    final token = _activeCancel;
    if (token == null) return false;
    return token.cancel();
  }

  final DebugLogService? _debugLog;
  final HttpStreamFn _httpStream;
  final ProcessRunFn _processRun;
  final WindowsSpawnFn _windowsSpawn;
  final SelfUpdateDownloadFn? _downloadToOverride;
  final SelfUpdateFetchTextFn? _fetchTextOverride;
  final SelfUpdateFetchBytesFn? _fetchBytesOverride;
  final ValidateWindowsManifestFn? _validateWindowsManifestOverride;
  final MacUpdateInstallFn? _macUpdateInstallOverride;
  final String? _expectedTeamIdOverride;
  final String? _windowsManifestPublicKeyOverride;
  final List<String>? _windowsManifestPublicKeysOverride;
  final String? _expectedWindowsSignerThumbprintOverride;
  final String? _expectedWindowsSignerPublisherOverride;

  SelfUpdateService({
    this._debugLog,
    HttpStreamFn? httpStream,
    ProcessRunFn? processRun,
    WindowsSpawnFn? windowsSpawn,
    @visibleForTesting SelfUpdateDownloadFn? downloadTo,
    @visibleForTesting SelfUpdateFetchTextFn? fetchText,
    @visibleForTesting SelfUpdateFetchBytesFn? fetchBytes,
    @visibleForTesting ValidateWindowsManifestFn? validateWindowsManifest,
    @visibleForTesting MacUpdateInstallFn? macUpdateInstall,
    @visibleForTesting this._expectedTeamIdOverride,
    @visibleForTesting this._windowsManifestPublicKeyOverride,
    @visibleForTesting this._windowsManifestPublicKeysOverride,
    @visibleForTesting this._expectedWindowsSignerThumbprintOverride,
    @visibleForTesting this._expectedWindowsSignerPublisherOverride,
  }) : _httpStream = httpStream ?? platformHttpStreamFn,
       _processRun = processRun ?? Process.run,
       _windowsSpawn = windowsSpawn ?? _defaultWindowsSpawn,
       _downloadToOverride = downloadTo,
       _fetchTextOverride = fetchText,
       _fetchBytesOverride = fetchBytes,
       _validateWindowsManifestOverride = validateWindowsManifest,
       _macUpdateInstallOverride = macUpdateInstall;

  static Future<WindowsSpawnResult> _defaultWindowsSpawn(
    String commandLine, {
    String? applicationName,
  }) =>
      WindowsProcessFfi.runAsync(commandLine, applicationName: applicationName);

  void _log(
    String event, {
    String? message,
    Map<String, Object?> Function()? detailsBuilder,
    DebugSeverity severity = DebugSeverity.info,
  }) {
    final log = _debugLog;
    if (log == null || !log.isEnabled) return;
    log.logLazy(
      category: DebugLogCategory.update,
      event: event,
      messageBuilder: message == null ? null : () => message,
      detailsBuilder: detailsBuilder,
      severity: severity,
    );
  }

  /// Returns true on Windows or macOS only; the platforms where self-update
  /// is implemented. Linux and others fall back to the existing "View" link.
  /// Portable Windows builds (marked by a `portable.txt` file next to the
  /// executable) also return false: there is no MSI install state to upgrade,
  /// and the user is expected to replace the unzipped folder manually.
  static bool isSupported() {
    if (Platform.isWindows && isPortable()) return false;
    return Platform.isWindows || Platform.isMacOS;
  }

  /// Detects the portable Windows build. The portable ZIP ships with a
  /// `portable.txt` marker file alongside `dacx.exe`; MSI installs do not.
  static bool isPortable() {
    if (!Platform.isWindows) return false;
    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      return File(p.join(exeDir.path, 'portable.txt')).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// Picks the asset whose name ends with [suffix] (case-insensitive).
  /// Returns null if no match is found.
  static UpdateAsset? pickAsset(List<UpdateAsset> assets, String suffix) {
    final lowerSuffix = suffix.toLowerCase();
    for (final a in assets) {
      if (a.name.toLowerCase().endsWith(lowerSuffix)) return a;
    }
    return null;
  }

  /// Picks the asset whose name matches [pattern] (case-insensitive).
  /// Returns null if no match is found.
  static UpdateAsset? pickAssetByPattern(
    List<UpdateAsset> assets,
    RegExp pattern,
  ) {
    for (final a in assets) {
      if (pattern.hasMatch(a.name)) return a;
    }
    return null;
  }

  /// Looks up the SHA256 hex digest for [assetName] inside SHA256SUMS-style
  /// text content. Format: `<64-hex>  <filename>` per POSIX (two spaces).
  /// Returns null if not found or content is malformed.
  static String? parseChecksumsFile(String text, String assetName) {
    final target = p.basename(assetName);
    for (final rawLine in const LineSplitter().convert(text)) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final spIdx = line.indexOf('  ');
      if (spIdx != 64) continue;
      final hash = line.substring(0, 64);
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hash)) continue;
      final nameRaw = line.substring(66).trim();
      final name = nameRaw.startsWith('*') ? nameRaw.substring(1) : nameRaw;
      if (p.basename(name) == target) return hash.toLowerCase();
    }
    return null;
  }

  /// Whether [url] may be used for self-update downloads (GitHub hosts only).
  static bool isAllowedDownloadUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
    return _isAllowedHost(uri.host);
  }

  static bool _isAllowedHost(String host) {
    final h = host.toLowerCase();
    if (_allowedHosts.contains(h)) return true;
    // GitHub serves release-asset downloads from rotating *.githubusercontent.com
    return h == 'githubusercontent.com' || h.endsWith('.githubusercontent.com');
  }

  static String normalizeCertificateThumbprint(String value) {
    return value.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toUpperCase();
  }

  static ({String status, String thumbprint, String publisher, String message})
  parseAuthenticodeStatus(String text) {
    final line = const LineSplitter()
        .convert(text)
        .map((s) => s.trim())
        .firstWhere((s) => s.isNotEmpty, orElse: () => '');
    final parts = line.split('|');
    final hasPublisherField =
        parts.length > 3 && parts[2].startsWith('publisher:');
    return (
      status: parts.isNotEmpty ? parts[0].trim() : '',
      thumbprint: parts.length > 1
          ? normalizeCertificateThumbprint(parts[1])
          : '',
      publisher: hasPublisherField
          ? parts[2].substring('publisher:'.length).trim()
          : '',
      message: hasPublisherField
          ? parts.sublist(3).join('|').trim()
          : (parts.length > 2 ? parts.sublist(2).join('|').trim() : ''),
    );
  }

  static Future<bool> verifyEd25519Signature({
    required List<int> message,
    required List<int> signature,
    required String publicKeyBase64,
  }) async {
    final publicKeyBytes = base64Decode(publicKeyBase64.trim());
    final algorithm = cryptography.Ed25519();
    return algorithm.verify(
      message,
      signature: cryptography.Signature(
        signature,
        publicKey: cryptography.SimplePublicKey(
          publicKeyBytes,
          type: cryptography.KeyPairType.ed25519,
        ),
      ),
    );
  }

  /// Cross-platform "Dacx update cache" dir. Mirrors the env-var pattern used
  /// by [InstanceModeService] rather than pulling in path_provider.
  @visibleForTesting
  static Directory? updateCacheDirOverride;

  static Directory updateCacheDir() {
    final override = updateCacheDirOverride;
    if (override != null) return override;

    final env = Platform.environment;
    String? base;
    if (Platform.isWindows) {
      base = env['LOCALAPPDATA'];
      if (base != null && base.isNotEmpty) {
        return Directory(p.join(base, 'Dacx', 'updates'));
      }
    } else if (Platform.isMacOS) {
      final home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        return Directory(p.join(home, 'Library', 'Caches', 'Dacx', 'updates'));
      }
    } else if (Platform.isLinux) {
      final cache = env['XDG_CACHE_HOME'];
      if (cache != null && cache.isNotEmpty) {
        return Directory(p.join(cache, 'dacx', 'updates'));
      }
      final home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        return Directory(p.join(home, '.cache', 'dacx', 'updates'));
      }
    }
    return Directory(p.join(Directory.systemTemp.path, 'dacx-updates'));
  }

  /// Test hook for the Windows self-update pipeline without relying on
  /// [Platform.isWindows] in unit tests.
  @visibleForTesting
  Future<SelfUpdateResult> applyWindowsUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) {
    return _applyWindows(info, onProgress: onProgress);
  }

  /// Test hook for the macOS self-update pipeline without relying on
  /// [Platform.isMacOS] or the native XPC helper.
  @visibleForTesting
  Future<SelfUpdateResult> applyMacosUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) {
    return _applyMacos(info, onProgress: onProgress);
  }

  /// Maps an XPC helper rejection message to a [SelfUpdateOutcome].
  @visibleForTesting
  static SelfUpdateResult mapMacInstallRejection(String message) {
    if (message.contains('codesign:') || message.contains('gatekeeper:')) {
      return SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: message,
      );
    }
    if (message.contains('SHA256 mismatch') ||
        message.contains('checksumHex')) {
      return SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: message,
      );
    }
    if (message.contains('ditto')) {
      return SelfUpdateResult(
        SelfUpdateOutcome.extractionFailed,
        message: message,
      );
    }
    final lower = message.toLowerCase();
    if (lower.contains('team id') || lower.contains('teamid')) {
      return SelfUpdateResult(
        SelfUpdateOutcome.teamIdMismatch,
        message: message,
      );
    }
    if (lower.contains('bundle id') ||
        lower.contains('bundle identifier') ||
        lower.contains('cfbundleidentifier')) {
      return SelfUpdateResult(
        SelfUpdateOutcome.bundleIdentifierMismatch,
        message: message,
      );
    }
    if (lower.contains('version mismatch') ||
        lower.contains('cfbundleversion') ||
        lower.contains('bundle version')) {
      return SelfUpdateResult(
        SelfUpdateOutcome.versionMismatch,
        message: message,
      );
    }
    if (lower.contains('/applications/dacx.app') ||
        lower.contains('not in /applications') ||
        lower.contains('install path') ||
        lower.contains('containment')) {
      return SelfUpdateResult(
        SelfUpdateOutcome.gatekeeperRejected,
        message: message,
      );
    }
    return SelfUpdateResult(SelfUpdateOutcome.spawnFailed, message: message);
  }

  /// Test hook for [_validateWindowsManifestImpl] without download orchestration.
  @visibleForTesting
  Future<SelfUpdateResult> validateWindowsManifestForTesting({
    required List<int> manifestBytes,
    required List<int> signatureBytes,
    required String version,
    required String assetName,
  }) {
    return _validateWindowsManifestImpl(
      manifestBytes: manifestBytes,
      signatureBytes: signatureBytes,
      version: version,
      assetName: assetName,
    );
  }

  /// Test hook for [_validateWindowsInstallerSignature] without MSI download.
  @visibleForTesting
  Future<SelfUpdateResult> validateWindowsInstallerSignatureForTesting(
    File file,
  ) {
    return _validateWindowsInstallerSignature(file);
  }

  /// Top-level orchestrator. On success returns [SelfUpdateOutcome.spawned]
  /// Caller should then call `exit(0)` (the spawned helper/watchdog has
  /// taken over).
  Future<SelfUpdateResult> applyUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    if (!isSupported()) {
      return const SelfUpdateResult(SelfUpdateOutcome.unsupportedPlatform);
    }
    if (_installInFlight) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: updateInProgressMessage,
      );
    }
    _installInFlight = true;
    SelfUpdateResult result;
    try {
      if (Platform.isWindows) {
        result = await _applyWindows(info, onProgress: onProgress);
      } else if (Platform.isMacOS) {
        result = await _applyMacos(info, onProgress: onProgress);
      } else {
        result = const SelfUpdateResult(SelfUpdateOutcome.unsupportedPlatform);
      }
    } catch (e, st) {
      _log(
        'self_update_failed',
        message: e.toString(),
        severity: DebugSeverity.error,
        detailsBuilder: () => {'stack': st.toString()},
      );
      result = SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: e.toString(),
      );
    }
    if (result.outcome != SelfUpdateOutcome.spawned) {
      _installInFlight = false;
      if (result.outcome == SelfUpdateOutcome.cancelled) {
        _log('self_update_cancelled');
      } else if (result.outcome != SelfUpdateOutcome.unsupportedPlatform) {
        final failed = result;
        _log(
          'self_update_outcome',
          message: failed.message,
          severity: DebugSeverity.error,
          detailsBuilder: () => {
            'outcome': failed.outcome.name,
            'platform': Platform.operatingSystem,
            'target_version': info.version,
          },
        );
      }
    }
    return result;
  }

  // ─────────────────────────────────────────────── Windows path

  Future<SelfUpdateResult> _applyWindows(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    final cancelToken = SelfUpdateCancelToken();
    _activeCancel = cancelToken;
    try {
      return await _applyWindowsGuarded(
        info,
        cancelToken,
        onProgress: onProgress,
      );
    } finally {
      cancelToken.lock();
      if (identical(_activeCancel, cancelToken)) _activeCancel = null;
    }
  }

  Future<SelfUpdateResult> _applyWindowsGuarded(
    UpdateInfo info,
    SelfUpdateCancelToken cancelToken, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    final cacheDir = updateCacheDir();
    // Own the update directory before touching its contents. This is the
    // cross-process guard and must stay ahead of cleanup and downloads.
    final lease = await WindowsUpdateLease.tryAcquire(directory: cacheDir);
    if (lease == null) {
      _log(
        'self_update_already_in_progress',
        message: updateInProgressMessage,
        severity: DebugSeverity.warn,
        detailsBuilder: () => {'cache_dir': cacheDir.path},
      );
      return const SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: updateInProgressMessage,
      );
    }

    try {
      await _cleanUpdateCache(cacheDir);
      final asset = pickAssetByPattern(
        info.assets,
        RegExp(r'^Dacx-Windows-x64\.msi$', caseSensitive: false),
      );
      final checksums = pickAsset(info.assets, 'SHA256SUMS-Windows-x64.txt');
      final manifest = pickAsset(info.assets, _windowsManifestName);
      final manifestSignature = pickAsset(
        info.assets,
        _windowsManifestSignatureName,
      );
      if (asset == null) {
        return const SelfUpdateResult(SelfUpdateOutcome.missingAsset);
      }
      if (checksums == null) {
        return const SelfUpdateResult(SelfUpdateOutcome.missingChecksums);
      }
      if (manifest == null || manifestSignature == null) {
        return const SelfUpdateResult(SelfUpdateOutcome.missingSignature);
      }

      // Private per-attempt directory: a later attempt can never delete or
      // overwrite this MSI, and a successful helper handoff keeps it safe.
      final attemptDir = await _createUpdateAttemptDir(cacheDir);
      if (attemptDir == null) {
        return const SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: 'Could not create a private update attempt directory.',
        );
      }
      final msiPath = File(p.join(attemptDir.path, p.basename(asset.name)));
      var spawned = false;
      try {
        final result = await _installWindowsMsi(
          info,
          cancelToken,
          asset: asset,
          checksums: checksums,
          manifest: manifest,
          manifestSignature: manifestSignature,
          attemptDir: attemptDir,
          msiPath: msiPath,
          onProgress: onProgress,
        );
        spawned = result.outcome == SelfUpdateOutcome.spawned;
        return result;
      } finally {
        // Any outcome other than a successful spawn leaves nothing behind.
        if (!spawned) await _deleteUpdateAttemptDir(attemptDir);
      }
    } finally {
      await lease.release();
    }
  }

  Future<Directory?> _createUpdateAttemptDir(Directory cacheDir) async {
    try {
      final startedAtMs = DateTime.now().millisecondsSinceEpoch;
      return await cacheDir.createTemp('attempt-$startedAtMs-');
    } catch (e) {
      _log(
        'self_update_attempt_dir_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
      return null;
    }
  }

  Future<void> _deleteUpdateAttemptDir(Directory attemptDir) async {
    try {
      final handoffMarker = File(
        p.join(attemptDir.path, windowsUpdateHandoffMarkerName),
      );
      if (handoffMarker.existsSync()) {
        // The helper may be live even though the spawn result is unknown.
        _log(
          'self_update_attempt_cleanup_skipped_handoff',
          message: attemptDir.path,
          severity: DebugSeverity.warn,
        );
        return;
      }
      if (attemptDir.existsSync()) await attemptDir.delete(recursive: true);
    } catch (e) {
      _log(
        'self_update_attempt_cleanup_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }

  Future<void> _clearUpdateHandoffMarker(Directory attemptDir) async {
    try {
      final marker = File(
        p.join(attemptDir.path, windowsUpdateHandoffMarkerName),
      );
      if (marker.existsSync()) await marker.delete();
    } catch (e) {
      _log(
        'self_update_handoff_marker_clear_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }

  Future<SelfUpdateResult> _installWindowsMsi(
    UpdateInfo info,
    SelfUpdateCancelToken cancelToken, {
    required UpdateAsset asset,
    required UpdateAsset checksums,
    required UpdateAsset manifest,
    required UpdateAsset manifestSignature,
    required Directory attemptDir,
    required File msiPath,
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    String checksumsBody;
    List<int> manifestBytes;
    List<int> manifestSignatureBytes;
    try {
      await attemptDir.create(recursive: true);
      await _downloadTo(asset.downloadUrl, msiPath, onProgress: onProgress);
      if (cancelToken.isCancelled) {
        return const SelfUpdateResult(SelfUpdateOutcome.cancelled);
      }
      cancelToken.lock();
      checksumsBody = await _fetchText(checksums.downloadUrl);
      manifestBytes = await _fetchBytes(manifest.downloadUrl);
      final manifestSignatureBody = await _fetchText(
        manifestSignature.downloadUrl,
      );
      manifestSignatureBytes = base64Decode(manifestSignatureBody.trim());
    } on SelfUpdateCancelledException {
      return const SelfUpdateResult(SelfUpdateOutcome.cancelled);
    } catch (e) {
      return SelfUpdateResult(
        SelfUpdateOutcome.downloadFailed,
        message: e.toString(),
      );
    }

    final manifestResult = await _validateWindowsManifest(
      manifestBytes: manifestBytes,
      signatureBytes: manifestSignatureBytes,
      version: info.version,
      assetName: asset.name,
    );
    if (manifestResult.outcome != SelfUpdateOutcome.spawned) {
      return manifestResult;
    }

    final expectedHash = parseChecksumsFile(checksumsBody, asset.name);
    if (expectedHash == null) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'No entry for asset in SHA256SUMS file',
      );
    }
    final actualHash = await _computeSha256(msiPath);
    if (actualHash != expectedHash) {
      return SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'expected $expectedHash, got $actualHash',
      );
    }

    final manifestHash = hashFromWindowsManifest(manifestBytes, asset.name);
    if (manifestHash == null) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'No MSI entry in signed update manifest',
      );
    }
    if (actualHash != manifestHash) {
      return SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'signed manifest expected $manifestHash, got $actualHash',
      );
    }

    final signerThumbprint = normalizeCertificateThumbprint(
      _expectedWindowsSignerThumbprintOverride ??
          expectedWindowsSignerThumbprint,
    );
    final signerPublisher =
        (_expectedWindowsSignerPublisherOverride ??
                expectedWindowsSignerPublisher)
            .trim();
    if (signerThumbprint.isNotEmpty || signerPublisher.isNotEmpty) {
      final signature = await _validateWindowsInstallerSignature(msiPath);
      if (signature.outcome != SelfUpdateOutcome.spawned) {
        return signature;
      }
    }

    final installedHelper = resolveWindowsUpdateHelperPath();
    if (installedHelper == null || installedHelper.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message:
            'dacx-update-helper.exe is missing next to the application. '
            'Reinstall Dacx from the official MSI.',
      );
    }
    final helperPath = stageWindowsUpdateHelper(
      installedHelperPath: installedHelper,
      updatesDirectory: attemptDir.path,
    );
    if (helperPath == null || helperPath.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message:
            'Could not copy dacx-update-helper.exe out of Program Files '
            'before installing the update.',
      );
    }

    try {
      await File(p.join(attemptDir.path, windowsUpdateHandoffMarkerName))
          .writeAsString(
            jsonEncode({
              'target_version': info.version,
              'started_at_ms': DateTime.now().millisecondsSinceEpoch,
            }),
            flush: true,
          );
    } catch (e) {
      // A partial marker must not strand an attempt that never handed off.
      await _clearUpdateHandoffMarker(attemptDir);
      return SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: 'Could not mark the update handoff: $e',
      );
    }

    try {
      final helperCmd = buildWindowsUpdateHelperCommandLine(
        helperPath: helperPath,
        dacxPid: pid,
        msiPath: msiPath.path,
        sha256: actualHash,
        thumbprint: signerThumbprint,
        publisher: signerPublisher,
        exePath: Platform.resolvedExecutable,
        relaunch: true,
      );
      final encoded = encodePowerShellCommand(
        buildWindowsHelperWmiBootstrapScript(helperCmd),
      );
      final commandLine = buildWindowsHelperLaunchCommandLine(encoded);
      final spawn = await _windowsSpawn(
        commandLine,
        applicationName: WindowsSystemPaths.powershell(),
      );
      if (!spawn.launched) {
        // No bootstrap process was created, so no helper can own the data.
        await _clearUpdateHandoffMarker(attemptDir);
        return SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: spawn.error ?? 'CreateProcessW failed',
        );
      }
      if (spawn.exitCode == null) {
        // The helper may have been created before the bootstrap timed out.
        // Keep the marker so no cleanup path deletes possibly-live data.
        return const SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: 'helper bootstrap timed out',
        );
      }
      if (spawn.exitCode != 0) {
        // WMI reported failure, so no helper was created.
        await _clearUpdateHandoffMarker(attemptDir);
        return SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: 'helper bootstrap exit ${spawn.exitCode}',
        );
      }
    } catch (e) {
      return SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: e.toString(),
      );
    }
    _log(
      'self_update_spawned',
      detailsBuilder: () => {
        'platform': 'windows',
        'msi': msiPath.path,
        'helper': helperPath,
        'pid': pid,
      },
    );
    return const SelfUpdateResult(SelfUpdateOutcome.spawned);
  }

  static String? hashFromWindowsManifest(
    List<int> manifestBytes,
    String assetName,
  ) {
    final decoded = jsonDecode(utf8.decode(manifestBytes));
    if (decoded is! Map<String, dynamic>) return null;
    final assets = decoded['assets'];
    if (assets is! Map) return null;
    final hash = assets[assetName];
    if (hash is! String) return null;
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hash)) return null;
    return hash.toLowerCase();
  }

  /// Escapes a path for use inside a PowerShell single-quoted string.
  @visibleForTesting
  static String escapePowerShellSingleQuoted(String value) {
    return value.replaceAll("'", "''");
  }

  /// Builds the `-Command` script that reads Authenticode for [msiPath].
  ///
  /// The MSI path is embedded in the script. PowerShell's `-Command <string>`
  /// form does **not** populate `$args` from trailing process argv (so
  /// `-LiteralPath $args[0]` always sees null and breaks Windows self-update).
  @visibleForTesting
  static String buildWindowsAuthenticodeCommand(String msiPath) {
    final pathLiteral = escapePowerShellSingleQuoted(msiPath);
    return [
      r"$ErrorActionPreference = 'Stop';",
      r"$securityModule = Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1';",
      r"Import-Module -Name $securityModule -Force -ErrorAction Stop;",
      "\$sig = Get-AuthenticodeSignature -LiteralPath '$pathLiteral';",
      r"if ($null -eq $sig) { Write-Output 'UnknownError|||Get-AuthenticodeSignature returned null'; exit 1 }",
      r"$thumb = if ($sig.SignerCertificate) { $sig.SignerCertificate.Thumbprint } else { '' };",
      r"$publisher = if ($sig.SignerCertificate) { $sig.SignerCertificate.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) } else { '' };",
      r"$status = if ($null -ne $sig.Status) { $sig.Status.ToString() } else { 'UnknownError' };",
      r"$message = if ($null -ne $sig.StatusMessage) { $sig.StatusMessage } else { '' };",
      r"Write-Output ($status + '|' + $thumb + '|publisher:' + $publisher + '|' + $message)",
    ].join(' ');
  }

  /// Builds the full command line passed to `CreateProcessW` to launch a
  /// PowerShell `-EncodedCommand` bootstrap with no console window. The first
  /// token becomes argv[0] when lpApplicationName is set, so it is the program.
  @visibleForTesting
  static String buildWindowsHelperLaunchCommandLine(String encodedCommand) {
    return 'powershell.exe -NoProfile -ExecutionPolicy Bypass '
        '-WindowStyle Hidden -EncodedCommand $encodedCommand';
  }

  /// Resolves `dacx-update-helper.exe` next to the running binary.
  @visibleForTesting
  static String? windowsUpdateHelperPathOverride;

  @visibleForTesting
  static String? resolveWindowsUpdateHelperPath() {
    final override = windowsUpdateHelperPathOverride;
    if (override != null) return override.isEmpty ? null : override;
    try {
      final helper = File(
        p.join(
          File(Platform.resolvedExecutable).parent.path,
          'dacx-update-helper.exe',
        ),
      );
      if (helper.existsSync()) return helper.path;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: update helper path probe failed: $e');
      }
    }
    return null;
  }

  /// Destination for a copy of the helper that can outlive msiexec replacing
  /// `Program Files\Dacx\dacx-update-helper.exe`.
  @visibleForTesting
  static String stagedWindowsUpdateHelperPath({
    required String updatesDirectory,
  }) {
    return p.join(updatesDirectory, 'dacx-update-helper.exe');
  }

  @visibleForTesting
  static void Function(String source, String dest)? windowsHelperCopyOverride;

  /// Copies the installed helper into the updates cache (a private per-attempt
  /// directory during self-update) so msiexec can replace the copy in Program
  /// Files while this process is still running.
  @visibleForTesting
  static String? stageWindowsUpdateHelper({
    required String installedHelperPath,
    String? updatesDirectory,
    Map<String, String>? environment,
  }) {
    final destDir =
        updatesDirectory ??
        p.join(
          (environment ?? Platform.environment)['LOCALAPPDATA'] ?? '',
          'Dacx',
          'updates',
        );
    if (destDir.isEmpty) return null;
    final dest = stagedWindowsUpdateHelperPath(updatesDirectory: destDir);
    try {
      final copy = windowsHelperCopyOverride;
      if (copy != null) {
        copy(installedHelperPath, dest);
      } else {
        Directory(destDir).createSync(recursive: true);
        File(installedHelperPath).copySync(dest);
      }
      return dest;
    } catch (_) {
      return null;
    }
  }

  /// UTF-16LE base64 for PowerShell `-EncodedCommand`.
  @visibleForTesting
  static String encodePowerShellCommand(String script) {
    final units = script.codeUnits;
    final bytes = Uint8List(units.length * 2);
    for (var i = 0; i < units.length; i++) {
      bytes[i * 2] = units[i] & 0xff;
      bytes[i * 2 + 1] = (units[i] >> 8) & 0xff;
    }
    return base64Encode(bytes);
  }

  /// Win32 command line for [dacx-update-helper.exe].
  @visibleForTesting
  static String buildWindowsUpdateHelperCommandLine({
    required String helperPath,
    required int dacxPid,
    required String msiPath,
    required String sha256,
    required String thumbprint,
    String publisher = '',
    String? exePath,
    bool relaunch = true,
  }) {
    String quote(String value) => '"${value.replaceAll('"', r'\"')}"';
    final exe = (exePath == null || exePath.isEmpty)
        ? ''
        : ' --exe ${quote(exePath)}';
    return '${quote(helperPath)} --pid $dacxPid --msi ${quote(msiPath)} '
        '--sha256 $sha256 --thumbprint ${quote(thumbprint)} '
        '--publisher ${quote(publisher)}'
        '$exe --relaunch ${relaunch ? 1 : 0}';
  }

  /// Tiny WMI bootstrap so the helper escapes Dacx's Job Object.
  /// No script files are written to disk (closes the PS1 TOCTOU window).
  @visibleForTesting
  static String buildWindowsHelperWmiBootstrapScript(String helperCommandLine) {
    final escaped = helperCommandLine.replaceAll("'", "''");
    return '''
\$ErrorActionPreference = 'Stop'
\$cmd = '$escaped'
\$result = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = \$cmd }
if (\$result.ReturnValue -ne 0) { exit \$result.ReturnValue }
exit 0
''';
  }

  // ─────────────────────────────────────────────── macOS path

  /// Test override for the running app bundle path. Null reads the real one.
  @visibleForTesting
  static String? runningBundlePathOverride;

  Future<SelfUpdateResult> _applyMacos(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    final teamId = _expectedTeamIdOverride ?? expectedTeamId;
    if (teamId.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.gatekeeperRejected,
        message: 'Self-update is misconfigured: DACX_APPLE_TEAM_ID was not set at build time.',
      );
    }
    // The XPC helper installs over /Applications/Dacx.app; any other bundle
    // would be quit and never replaced.
    final bundlePath =
        runningBundlePathOverride ??
        MacosInstallLocationService.appBundlePathForExecutable(
          Platform.resolvedExecutable,
        );
    if (bundlePath != null &&
        bundlePath != MacosInstallLocationService.expectedAppPath) {
      return const SelfUpdateResult(SelfUpdateOutcome.notInApplications);
    }
    final asset =
        pickAsset(info.assets, '-macos.zip') ??
        pickAsset(info.assets, 'macos.zip') ??
        pickAssetByPattern(
          info.assets,
          RegExp(r'^Dacx-macOS\.zip$', caseSensitive: false),
        );
    final checksums = pickAsset(info.assets, 'SHA256SUMS-macOS.txt');
    if (asset == null) {
      return const SelfUpdateResult(SelfUpdateOutcome.missingAsset);
    }
    if (checksums == null) {
      return const SelfUpdateResult(SelfUpdateOutcome.missingChecksums);
    }

    // Fetch the small checksums file in Dart (fast, testable) to get the
    // expected SHA256 hex. The heavy work, download, verify, extract,
    // codesign, swap, all happens in the unsandboxed XPC helper so that no
    // files are stamped with com.apple.provenance from our sandbox.
    final String checksumsBody;
    try {
      checksumsBody = await _fetchText(checksums.downloadUrl);
    } catch (e) {
      return SelfUpdateResult(
        SelfUpdateOutcome.downloadFailed,
        message: e.toString(),
      );
    }

    final expectedHash = parseChecksumsFile(checksumsBody, asset.name);
    if (expectedHash == null) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'No entry for asset in SHA256SUMS file',
      );
    }

    try {
      final install = _macUpdateInstallOverride ?? _defaultMacUpdateInstall;
      final reply = await install(
        zipUrl: asset.downloadUrl,
        checksumHex: expectedHash,
        installedAppPath: _macInstallPath,
        expectedTeamId: teamId,
        expectedVersion: info.version,
        relaunch: true,
      );
      final accepted = reply?['accepted'] == true;
      if (!accepted) {
        final err = reply?['error']?.toString();
        final message = (err != null && err.trim().isNotEmpty)
            ? err
            : 'XPC update helper rejected install';
        return mapMacInstallRejection(message);
      }
    } on PlatformException catch (e) {
      return SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: e.message ?? e.code,
      );
    } catch (e) {
      return SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: e.toString(),
      );
    }
    _log(
      'self_update_spawned',
      detailsBuilder: () => {
        'platform': 'macos',
        'zip_url': asset.downloadUrl,
        'install_path': _macInstallPath,
      },
    );
    return const SelfUpdateResult(SelfUpdateOutcome.spawned);
  }

  Future<Map<String, dynamic>?> _defaultMacUpdateInstall({
    required String zipUrl,
    required String checksumHex,
    required String installedAppPath,
    required String expectedTeamId,
    required String expectedVersion,
    required bool relaunch,
  }) {
    return _macUpdateChannel.invokeMapMethod<String, dynamic>(
      'installUpdateFromUrl',
      {
        'zipUrl': zipUrl,
        'checksumHex': checksumHex,
        'installedAppPath': installedAppPath,
        'expectedTeamId': expectedTeamId,
        'expectedVersion': expectedVersion,
        'relaunch': relaunch,
      },
    );
  }

  static const macUpdateChannelName = 'run.rosie.dacx/update';
  static const MethodChannel _macUpdateChannel = MethodChannel(
    macUpdateChannelName,
  );
}
