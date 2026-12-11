part of '../self_update_service.dart';

extension _SelfUpdateWindowsVerification on SelfUpdateService {
  Future<SelfUpdateResult> _validateWindowsManifest({
    required List<int> manifestBytes,
    required List<int> signatureBytes,
    required String version,
    required String assetName,
  }) {
    final override = _validateWindowsManifestOverride;
    if (override != null) {
      return override(
        manifestBytes: manifestBytes,
        signatureBytes: signatureBytes,
        version: version,
        assetName: assetName,
      );
    }
    return _validateWindowsManifestImpl(
      manifestBytes: manifestBytes,
      signatureBytes: signatureBytes,
      version: version,
      assetName: assetName,
    );
  }

  Future<SelfUpdateResult> _validateWindowsManifestImpl({
    required List<int> manifestBytes,
    required List<int> signatureBytes,
    required String version,
    required String assetName,
  }) async {
    final single = _windowsManifestPublicKeyOverride;
    final publicKeys = [
      ...(single != null
          ? [single]
          : (_windowsManifestPublicKeysOverride ??
                UpdateTrustConfig.windowsManifestPublicKeysBase64)),
    ].map((key) => key.trim()).where((key) => key.isNotEmpty).toList();
    if (publicKeys.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: 'Self-update is misconfigured: Windows update manifest public key is not set.',
      );
    }

    var isValid = false;
    Object? lastError;
    for (final publicKey in publicKeys) {
      try {
        if (await SelfUpdateService.verifyEd25519Signature(
          message: manifestBytes,
          signature: signatureBytes,
          publicKeyBase64: publicKey,
        )) {
          isValid = true;
          break;
        }
      } catch (e) {
        lastError = e;
      }
    }
    if (!isValid && lastError != null) {
      return SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: lastError.toString(),
      );
    }
    if (!isValid) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: 'Windows update manifest signature is invalid.',
      );
    }

    final decoded = jsonDecode(utf8.decode(manifestBytes));
    if (decoded is! Map<String, dynamic>) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: 'Windows update manifest is malformed.',
      );
    }
    if (decoded['version'] != version) {
      return SelfUpdateResult(
        SelfUpdateOutcome.versionMismatch,
        message: 'expected $version, got "${decoded['version']}"',
      );
    }
    final app = decoded['app'];
    if (app is! String || app.toLowerCase() != 'dacx') {
      return const SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: 'Windows update manifest app field is invalid.',
      );
    }
    final platform = decoded['platform'];
    if (platform is! String || platform.toLowerCase() != 'windows-x64') {
      return const SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: 'Windows update manifest platform field is invalid.',
      );
    }
    final releasedAt = decoded['released_at'];
    if (releasedAt is String) {
      final ts = DateTime.tryParse(releasedAt)?.toUtc();
      final now = DateTime.now().toUtc();
      if (ts == null ||
          ts.isBefore(DateTime.utc(2024)) ||
          ts.isAfter(now.add(const Duration(hours: 1)))) {
        return const SelfUpdateResult(
          SelfUpdateOutcome.signatureInvalid,
          message:
              'Windows update manifest released_at is invalid or out of range.',
        );
      }
    }
    final assets = decoded['assets'];
    if (assets is! Map || assets[assetName] is! String) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'Windows update manifest does not include the MSI asset.',
      );
    }
    return const SelfUpdateResult(SelfUpdateOutcome.spawned);
  }

  Future<SelfUpdateResult> _validateWindowsInstallerSignature(File file) async {
    final expected = SelfUpdateService.normalizeCertificateThumbprint(
      _expectedWindowsSignerThumbprintOverride ??
          SelfUpdateService.expectedWindowsSignerThumbprint,
    );
    final expectedPublisher =
        (_expectedWindowsSignerPublisherOverride ??
                SelfUpdateService.expectedWindowsSignerPublisher)
            .trim();
    if (expected.isEmpty && expectedPublisher.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: 'Self-update is misconfigured: DACX_WINDOWS_SIGNER_THUMBPRINT or DACX_WINDOWS_SIGNER_PUBLISHER was not set at build time.',
      );
    }

    final authenticodeCommand =
        SelfUpdateService.buildWindowsAuthenticodeCommand(file.path);
    final result = await _processRun(WindowsSystemPaths.powershell(), [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      authenticodeCommand,
    ]);
    if (result.exitCode != 0) {
      return SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: result.stderr.toString(),
      );
    }

    final parsed = SelfUpdateService.parseAuthenticodeStatus(
      result.stdout.toString(),
    );
    if (parsed.status != 'Valid') {
      return SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: parsed.message.isNotEmpty
            ? parsed.message
            : 'Authenticode status: ${parsed.status}',
      );
    }
    if (expectedPublisher.isNotEmpty &&
        parsed.publisher.toLowerCase() != expectedPublisher.toLowerCase()) {
      return SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message:
            'expected publisher $expectedPublisher, got "${parsed.publisher}"',
      );
    }
    if (expected.isNotEmpty && parsed.thumbprint != expected) {
      return SelfUpdateResult(
        SelfUpdateOutcome.signatureInvalid,
        message: 'expected signer $expected, got "${parsed.thumbprint}"',
      );
    }
    return const SelfUpdateResult(SelfUpdateOutcome.spawned);
  }
}
