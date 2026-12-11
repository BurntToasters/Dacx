part of '../self_update_service.dart';

/// macOS self-update pipeline: checksum preflight and the unsandboxed XPC
/// helper handoff.
extension _SelfUpdateMacos on SelfUpdateService {
  Future<SelfUpdateResult> _applyMacos(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    final teamId = _expectedTeamIdOverride ?? SelfUpdateService.expectedTeamId;
    if (teamId.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.gatekeeperRejected,
        message: 'Self-update is misconfigured: DACX_APPLE_TEAM_ID was not set at build time.',
      );
    }
    // The XPC helper installs over /Applications/Dacx.app; any other bundle
    // would be quit and never replaced.
    final bundlePath =
        SelfUpdateService.runningBundlePathOverride ??
        MacosInstallLocationService.appBundlePathForExecutable(
          Platform.resolvedExecutable,
        );
    if (bundlePath != null &&
        bundlePath != MacosInstallLocationService.expectedAppPath) {
      return const SelfUpdateResult(SelfUpdateOutcome.notInApplications);
    }
    final asset =
        SelfUpdateService.pickAsset(info.assets, '-macos.zip') ??
        SelfUpdateService.pickAsset(info.assets, 'macos.zip') ??
        SelfUpdateService.pickAssetByPattern(
          info.assets,
          RegExp(r'^Dacx-macOS\.zip$', caseSensitive: false),
        );
    final checksums = SelfUpdateService.pickAsset(
      info.assets,
      'SHA256SUMS-macOS.txt',
    );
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

    final expectedHash = SelfUpdateService.parseChecksumsFile(
      checksumsBody,
      asset.name,
    );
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
        installedAppPath: SelfUpdateService._macInstallPath,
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
        return SelfUpdateService.mapMacInstallRejection(message);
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
        'install_path': SelfUpdateService._macInstallPath,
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
    return SelfUpdateService._macUpdateChannel.invokeMapMethod<String, dynamic>(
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
}
