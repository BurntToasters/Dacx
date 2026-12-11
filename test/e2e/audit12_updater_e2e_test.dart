import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/playback/update_launch_policy.dart';
import 'package:dacx/services/self_update_service.dart';
import 'package:dacx/services/update_service.dart';
import 'package:dacx/services/windows_process_ffi.dart';
import 'package:dacx/services/windows_system_paths.dart';
import 'package:dacx/widgets/update_progress_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/audit12_report.dart';

const _releaseBase =
    'https://github.com/BurntToasters/Dacx/releases/download/v0.10.0';
const _releaseUrl =
    'https://github.com/BurntToasters/Dacx/releases/tag/v0.10.0';
const _msiName = 'Dacx-Windows-x64.msi';

final List<int> _msi = utf8.encode('audit12-msi-payload');

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

UpdateInfo _info(List<UpdateAsset> assets) =>
    UpdateInfo(version: '0.10.0', url: _releaseUrl, notes: '', assets: assets);

UpdateInfo _windowsInfo() => _info([
  const UpdateAsset(name: _msiName, downloadUrl: '$_releaseBase/$_msiName'),
  const UpdateAsset(
    name: 'SHA256SUMS-Windows-x64.txt',
    downloadUrl: '$_releaseBase/SHA256SUMS-Windows-x64.txt',
  ),
  const UpdateAsset(
    name: 'Dacx-update-manifest-Windows-x64.json',
    downloadUrl: '$_releaseBase/Dacx-update-manifest-Windows-x64.json',
  ),
  const UpdateAsset(
    name: 'Dacx-update-manifest-Windows-x64.json.sig',
    downloadUrl: '$_releaseBase/Dacx-update-manifest-Windows-x64.json.sig',
  ),
]);

UpdateInfo _macInfo() => _info(const [
  UpdateAsset(
    name: 'Dacx-macOS.zip',
    downloadUrl: '$_releaseBase/Dacx-macOS.zip',
  ),
  UpdateAsset(
    name: 'SHA256SUMS-macOS.txt',
    downloadUrl: '$_releaseBase/SHA256SUMS-macOS.txt',
  ),
]);

/// Windows pipeline with every download, verification and spawn seam faked.
/// The MSI bytes are [_msi]; [checksumHash] overrides the SHA256SUMS entry.
SelfUpdateService _windowsService({
  String? checksumHash,
  SelfUpdateResult manifestResult = const SelfUpdateResult(
    SelfUpdateOutcome.spawned,
  ),
  WindowsSpawnFn? windowsSpawn,
  String? signerThumbprint,
  ProcessRunFn? processRun,
}) {
  final hash = _sha(_msi);
  final manifest = utf8.encode(
    jsonEncode({
      'version': '0.10.0',
      'app': 'dacx',
      'platform': 'windows-x64',
      'released_at': DateTime.now().toUtc().toIso8601String(),
      'assets': {_msiName: hash},
    }),
  );
  return SelfUpdateService(
    downloadTo: (url, outFile, {onProgress}) async {
      await outFile.writeAsBytes(_msi);
    },
    fetchText: (url) async {
      if (url.contains('SHA256SUMS')) {
        return '${checksumHash ?? hash}  $_msiName\n';
      }
      return base64Encode([1, 2, 3]);
    },
    fetchBytes: (url) async => manifest,
    validateWindowsManifest: ({
      required manifestBytes,
      required signatureBytes,
      required version,
      required assetName,
    }) async => manifestResult,
    windowsSpawn:
        windowsSpawn ??
        (_, {applicationName}) async =>
            const WindowsSpawnResult(launched: true, exitCode: 0),
    expectedWindowsSignerThumbprintOverride: signerThumbprint,
    processRun: processRun,
  );
}

class _ResultService extends SelfUpdateService {
  _ResultService(this._result);

  final SelfUpdateResult _result;

  @override
  Future<SelfUpdateResult> applyUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async => _result;
}

Widget _app(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

void main() {
  final report = Audit12Report(
    'updater',
    expectedIds: [for (var i = 1; i <= 6; i++) 'M5.$i'],
  );
  tearDownAll(report.write);

  late Directory tempRoot;
  late Directory cacheDir;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('audit12-updater-');
    cacheDir = Directory(p.join(tempRoot.path, 'updates'));
    SelfUpdateService.updateCacheDirOverride = cacheDir;
    SelfUpdateService.windowsUpdateHelperPathOverride =
        r'C:\Program Files\Dacx\dacx-update-helper.exe';
    SelfUpdateService.windowsHelperCopyOverride = (source, dest) {
      File(dest).parent.createSync(recursive: true);
      File(dest).writeAsBytesSync(const [0]);
    };
  });

  tearDown(() {
    SelfUpdateService.runningBundlePathOverride = null;
    SelfUpdateService.updateCacheDirOverride = null;
    SelfUpdateService.windowsUpdateHelperPathOverride = null;
    SelfUpdateService.windowsHelperCopyOverride = null;
    tempRoot.deleteSync(recursive: true);
  });

  test(
    'M5.1 a macOS update from a bundle outside /Applications installs nothing',
    () async {
      SelfUpdateService.runningBundlePathOverride =
          '/Users/tester/Downloads/Dacx.app';
      var helperCalls = 0;
      final svc = SelfUpdateService(
        expectedTeamIdOverride: 'TEAM123',
        fetchText: (_) async => '${'a' * 64}  Dacx-macOS.zip\n',
        macUpdateInstall:
            ({
              required zipUrl,
              required checksumHex,
              required installedAppPath,
              required expectedTeamId,
              required expectedVersion,
              required relaunch,
            }) async {
              helperCalls++;
              return {'accepted': true};
            },
      );

      final outside = await svc.applyMacosUpdate(_macInfo());
      expect(outside.outcome, SelfUpdateOutcome.notInApplications);
      expect(helperCalls, 0);

      SelfUpdateService.runningBundlePathOverride = '/Applications/Dacx.app';
      final installed = await svc.applyMacosUpdate(_macInfo());
      expect(installed.outcome, SelfUpdateOutcome.spawned);
      expect(helperCalls, 1);
      report.pass('M5.1');
    },
  );

  testWidgets(
    'M5.2 notInApplications shows the move-to-Applications message and manual download',
    (tester) async {
      final l10n = lookupAppLocalizations(const Locale('en'));
      var manualCalls = 0;
      final service = _ResultService(
        const SelfUpdateResult(SelfUpdateOutcome.notInApplications),
      );
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<SelfUpdateResult>(
                context: context,
                barrierDismissible: false,
                builder: (_) => UpdateProgressDialog(
                  info: const UpdateInfo(
                    version: '0.10.0',
                    url: _releaseUrl,
                    notes: '',
                  ),
                  service: service,
                  onManualDownload: () => manualCalls++,
                  cancelSupported: false,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump();

      expect(find.text(l10n.updateErrorNotInApplications), findsOneWidget);
      final manual = find.text(l10n.updateDialogDownloadManually);
      expect(manual, findsOneWidget);
      await tester.tap(manual);
      await tester.pumpAndSettle();
      expect(manualCalls, 1);
      report.pass('M5.2');
    },
  );

  test('M5.3 the bootstrap runs powershell.exe with -NoProfile as the second token', () async {
    String? commandLine;
    String? spawnedApp;
    final svc = _windowsService(
      windowsSpawn: (line, {applicationName}) async {
        commandLine = line;
        spawnedApp = applicationName;
        return const WindowsSpawnResult(launched: true, exitCode: 0);
      },
    );

    final result = await svc.applyWindowsUpdate(_windowsInfo());
    expect(result.outcome, SelfUpdateOutcome.spawned);
    final tokens = commandLine!.split(' ');
    expect(tokens.first, 'powershell.exe');
    expect(tokens[1], '-NoProfile');
    expect(spawnedApp, WindowsSystemPaths.powershell());
    report.pass('M5.3');
  });

  test(
    'M5.4 a waited bootstrap with no exit code is a failed spawn, not spawned',
    () async {
      final svc = _windowsService(
        windowsSpawn: (_, {applicationName}) async =>
            const WindowsSpawnResult(launched: true),
      );

      final result = await svc.applyWindowsUpdate(_windowsInfo());
      expect(result.outcome, SelfUpdateOutcome.spawnFailed);
      expect(result.message, 'helper bootstrap timed out');
      report.pass('M5.4');
    },
  );

  test('M5.5 a manifest, checksum, signature or spawn failure deletes the downloaded MSI', () async {
    final msiPath = p.join(cacheDir.path, _msiName);
    final cases = <String, SelfUpdateService>{
      'manifest': _windowsService(
        manifestResult: const SelfUpdateResult(
          SelfUpdateOutcome.signatureInvalid,
        ),
      ),
      'checksum': _windowsService(checksumHash: 'b' * 64),
      'installer signature': _windowsService(
        signerThumbprint: 'A1B2C3',
        processRun: (_, _) async =>
            ProcessResult(0, 0, 'NotSigned|A1B2C3|unsigned', ''),
      ),
      'spawn': _windowsService(
        windowsSpawn: (_, {applicationName}) async => const WindowsSpawnResult(
          launched: false,
          error: 'CreateProcessW failed',
        ),
      ),
    };

    for (final entry in cases.entries) {
      final result = await entry.value.applyWindowsUpdate(_windowsInfo());
      expect(
        result.outcome,
        isNot(SelfUpdateOutcome.spawned),
        reason: entry.key,
      );
      expect(File(msiPath).existsSync(), isFalse, reason: entry.key);
    }
    report.pass('M5.5');
  });

  test('M5.6 a non-string target_version is treated as no marker', () {
    final decision = UpdateLaunchPolicy.decide(
      marker: {'target_version': 110, 'started_at_ms': 1000},
      nowEpochMs: 1000,
      actualVersion: '0.10.0',
    );
    expect(decision.kind, UpdateLaunchNoticeKind.none);
    expect(decision.shouldShow, isFalse);
    report.pass('M5.6');
  });
}
