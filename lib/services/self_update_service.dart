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
part 'self_update/self_update_windows.dart';
part 'self_update/self_update_macos.dart';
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
  /// handoff was started. The helper may still own the MSI and its own staged
  /// copy, so only [removeInstalledUpdates] deletes a marked directory.
  static const String windowsUpdateHandoffMarkerName = 'update_handoff.json';

  bool _installInFlight = false;
  SelfUpdateCancelToken? _activeCancel;

  /// Removes the installers of updates that [installedVersion] already
  /// contains. Their helper has finished its work, whatever their age.
  Future<void> removeInstalledUpdates(String installedVersion) =>
      _removeInstalledUpdates(installedVersion);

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
  Future<SelfUpdateResult> applyMacosUpdate(UpdateInfo info) {
    return _applyMacos(info);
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
        result = await _applyMacos(info);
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
  }) {
    final destDir =
        updatesDirectory ??
        p.join(Platform.environment['LOCALAPPDATA'] ?? '', 'Dacx', 'updates');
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

  static const macUpdateChannelName = 'run.rosie.dacx/update';
  static const MethodChannel _macUpdateChannel = MethodChannel(
    macUpdateChannelName,
  );
}
