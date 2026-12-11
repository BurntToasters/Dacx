import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/services/self_update/windows_update_lease.dart';
import 'package:dacx/services/self_update_service.dart';
import 'package:dacx/services/update_service.dart';
import 'package:dacx/services/windows_process_ffi.dart';
import 'package:dacx/widgets/update_progress_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _releaseBase =
    'https://github.com/BurntToasters/Dacx/releases/download/v0.10.0';
const _releaseUrl =
    'https://github.com/BurntToasters/Dacx/releases/tag/v0.10.0';
const _msiName = 'Dacx-Windows-x64.msi';
const _auditedCandidateVersion = '1.1.0-beta.2';
const _fixtureVersion = '0.10.0';

final List<int> _msiBytes = utf8.encode('beta2-update-concurrency-msi-payload');
final String _msiHash = sha256.convert(_msiBytes).toString();
final List<int> _manifestBytes = utf8.encode(
  jsonEncode({
    'version': _fixtureVersion,
    'app': 'dacx',
    'platform': 'windows-x64',
    'released_at': '2026-01-01T00:00:00Z',
    'assets': {_msiName: _msiHash},
  }),
);

UpdateInfo _windowsInfo() => const UpdateInfo(
  version: _fixtureVersion,
  url: _releaseUrl,
  notes: '',
  assets: [
    UpdateAsset(name: _msiName, downloadUrl: '$_releaseBase/$_msiName'),
    UpdateAsset(
      name: 'SHA256SUMS-Windows-x64.txt',
      downloadUrl: '$_releaseBase/SHA256SUMS-Windows-x64.txt',
    ),
    UpdateAsset(
      name: 'Dacx-update-manifest-Windows-x64.json',
      downloadUrl: '$_releaseBase/Dacx-update-manifest-Windows-x64.json',
    ),
    UpdateAsset(
      name: 'Dacx-update-manifest-Windows-x64.json.sig',
      downloadUrl: '$_releaseBase/Dacx-update-manifest-Windows-x64.json.sig',
    ),
  ],
);

/// Decodes the UTF-16LE base64 payload of a PowerShell `-EncodedCommand`.
String _decodePowerShellEncodedCommand(String commandLine) {
  const marker = '-EncodedCommand ';
  final index = commandLine.indexOf(marker);
  if (index < 0) {
    throw StateError('command line has no -EncodedCommand: $commandLine');
  }
  final encoded = commandLine.substring(index + marker.length).trim();
  final bytes = base64Decode(encoded);
  final codeUnits = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    codeUnits.add(bytes[i] | (bytes[i + 1] << 8));
  }
  return String.fromCharCodes(codeUnits);
}

typedef _DownloadHook = Future<void> Function(
  File outFile,
  void Function(SelfUpdateProgress)? onProgress,
);

/// Counts every pipeline seam so a rejected attempt can prove it never
/// downloaded, fetched, verified, or spawned anything.
class _PipelineHooks {
  _PipelineHooks({this.download});

  final _DownloadHook? download;
  int downloadCalls = 0;
  int fetchTextCalls = 0;
  int fetchBytesCalls = 0;
  int manifestChecks = 0;
  int spawnCalls = 0;
  String? attemptDir;
  String? spawnedCommandLine;

  SelfUpdateService service({WindowsSpawnFn? windowsSpawn}) {
    return SelfUpdateService(
      downloadTo: (url, outFile, {onProgress}) async {
        downloadCalls++;
        attemptDir = outFile.parent.path;
        final hook = download;
        if (hook != null) {
          await hook(outFile, onProgress);
          return;
        }
        await outFile.writeAsBytes(_msiBytes);
        onProgress?.call(
          SelfUpdateProgress(_msiBytes.length, _msiBytes.length),
        );
      },
      fetchText: (url) async {
        fetchTextCalls++;
        if (url.contains('SHA256SUMS')) return '$_msiHash  $_msiName\n';
        return base64Encode(const [1, 2, 3]);
      },
      fetchBytes: (url) async {
        fetchBytesCalls++;
        return _manifestBytes;
      },
      validateWindowsManifest:
          ({
            required manifestBytes,
            required signatureBytes,
            required version,
            required assetName,
          }) async {
            manifestChecks++;
            return const SelfUpdateResult(SelfUpdateOutcome.spawned);
          },
      windowsSpawn:
          windowsSpawn ??
          (line, {applicationName}) async {
            spawnCalls++;
            spawnedCommandLine = line;
            return const WindowsSpawnResult(launched: true, exitCode: 0);
          },
    );
  }
}

/// Writes the payload, signals that the download is in flight, then waits.
class _BarrierDownload {
  final Completer<void> started = Completer<void>();
  final Completer<void> proceed = Completer<void>();

  Future<void> call(
    File outFile,
    void Function(SelfUpdateProgress)? onProgress,
  ) async {
    await outFile.writeAsBytes(_msiBytes);
    onProgress?.call(SelfUpdateProgress(_msiBytes.length, _msiBytes.length));
    if (!started.isCompleted) started.complete();
    await proceed.future;
  }
}

/// Service double for exercising `triggerUpdateAction` orchestration without
/// any download, verification, spawn, or installer.
class _ResultService extends SelfUpdateService {
  _ResultService(this.outcome);

  final SelfUpdateOutcome outcome;

  @override
  Future<SelfUpdateResult> applyUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async => SelfUpdateResult(outcome);
}

class _DelayedResultService extends SelfUpdateService {
  _DelayedResultService(this.started, this.result);

  final Completer<void> started;
  final Completer<SelfUpdateResult> result;

  @override
  Future<SelfUpdateResult> applyUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) {
    if (!started.isCompleted) started.complete();
    return result.future;
  }
}

Widget _app(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

/// Widget tests run inside a fake-async zone: the continuations of real file
/// I/O (for example the pending-marker write that [triggerUpdateAction] awaits
/// before it returns) only run when the test yields to the real event loop and
/// then flushes the fake queue again. Poll [done] with both.
Future<void> _realIoDelay(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 32 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pump();
}

class _LeaseWorker {
  _LeaseWorker(this.process, this.releaseFile, this.stderrText);

  final Process process;
  final File releaseFile;
  final StringBuffer stderrText;
  bool _released = false;

  Future<void> releaseAndWait() async {
    if (_released) return;
    _released = true;
    releaseFile.writeAsStringSync('release', flush: true);
    final code = await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    if (code != 0) {
      fail('lease worker exited $code: ${stderrText.toString()}');
    }
  }

  Future<void> killAndWait() async {
    if (_released) return;
    _released = true;
    process.kill(ProcessSignal.sigkill);
    await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () => -1,
    );
  }
}

class _ConcurrencyReport {
  _ConcurrencyReport(this.expectedIds);

  static const String schema = 'dacx.e2e.beta2.update-concurrency.v2';

  final List<String> expectedIds;
  final Set<String> passed = <String>{};

  void pass(String id) => passed.add(id);

  String get path {
    final dir =
        Platform.environment['DACX_E2E_REPORT_DIR'] ??
        'test-results/e2e/${Platform.operatingSystem}';
    return p.join(dir, 'beta2-update-concurrency-report.json');
  }

  Map<String, Object?> toJson() {
    final expected = [...expectedIds]..sort();
    final passedSorted = [...passed]..sort();
    final missing = expected
        .where((id) => !passed.contains(id))
        .toList(growable: false);
    final complete = missing.isEmpty;
    final scenarios = <String, String>{
      for (final id in expected) id: passed.contains(id) ? 'passed' : 'failed',
    };
    return <String, Object?>{
      'schema': schema,
      'area': 'update-concurrency',
      'candidate': {
        'version': _auditedCandidateVersion,
        'platform': 'windows-x64',
        'baseline': '4f04c75cc9d4d9785b1ab018edd9bc03d01d1ae5',
      },
      'fixture': {'target_version': _fixtureVersion, 'msi': _msiName},
      'scenarios': scenarios,
      'expected': expected,
      'passed': passedSorted,
      'missing': missing,
      'complete': complete,
      'status': complete ? 'passed' : 'failed',
      'platform': Platform.operatingSystem,
    };
  }

  void write() {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(toJson())}\n',
    );
  }
}

Future<void> _waitForFile(
  File file, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!file.existsSync()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('timed out waiting for ${file.path}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

String? _findDartExecutable() {
  final dartName = Platform.isWindows ? 'dart.exe' : 'dart';
  final candidates = <String>[];
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    candidates.add(
      p.join(flutterRoot, 'bin', 'cache', 'dart-sdk', 'bin', dartName),
    );
  }
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 12; i++) {
    candidates.add(p.join(dir.path, 'cache', 'dart-sdk', 'bin', dartName));
    candidates.add(p.join(dir.path, 'dart-sdk', 'bin', dartName));
    candidates.add(p.join(dir.path, 'bin', dartName));
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  try {
    final which = Process.runSync(Platform.isWindows ? 'where' : 'which', [
      'dart',
    ]);
    if (which.exitCode == 0) {
      for (final line in const LineSplitter().convert(
        which.stdout.toString(),
      )) {
        final candidate = line.trim();
        if (candidate.isNotEmpty && File(candidate).existsSync()) {
          return candidate;
        }
      }
    }
  } catch (_) {
    // Fall through to the explicit failure below.
  }
  return null;
}

String _workerScriptPath() {
  final direct = p.normalize(
    p.join(
      Directory.current.path,
      'test',
      'support',
      'beta2_update_lock_worker.dart',
    ),
  );
  if (File(direct).existsSync()) return direct;
  try {
    final sibling = p.normalize(
      p.join(
        File(Platform.script.toFilePath()).parent.path,
        '..',
        'support',
        'beta2_update_lock_worker.dart',
      ),
    );
    if (File(sibling).existsSync()) return sibling;
  } catch (_) {
    // Fall through to the explicit failure below.
  }
  throw StateError(
    'cannot find beta2_update_lock_worker.dart from ${Directory.current.path}',
  );
}

Future<void> _waitForLeaseRelease(Directory directory) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (true) {
    final probe = await WindowsUpdateLease.tryAcquire(directory: directory);
    if (probe != null) {
      await probe.release();
      return;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('The killed lease holder never released its OS lock.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<_LeaseWorker> _startLeaseWorker(
  Directory lockDir,
  Directory controlDir,
) async {
  final dart = _findDartExecutable();
  if (dart == null) {
    fail(
      'Could not locate a Dart executable for the real two-process lease test. '
      'Run under a Flutter SDK so FLUTTER_ROOT points at it.',
    );
  }
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final ready = File(p.join(controlDir.path, 'worker-ready-$stamp.txt'));
  final release = File(p.join(controlDir.path, 'worker-release-$stamp.txt'));
  final process = await Process.start(dart, [
    _workerScriptPath(),
    lockDir.path,
    ready.path,
    release.path,
  ]);
  final stderrText = StringBuffer();
  unawaited(process.stdout.drain<void>());
  unawaited(process.stderr.forEach(stderrText.write));

  try {
    await _waitForFile(ready);
  } catch (_) {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () => -1,
    );
    rethrow;
  }
  final readyText = ready.readAsStringSync();
  if (!readyText.startsWith('ready')) {
    await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () => -1,
    );
    fail('lease worker did not acquire: "$readyText" ${stderrText.toString()}');
  }
  return _LeaseWorker(process, release, stderrText);
}

void main() {
  final report = _ConcurrencyReport([for (var i = 1; i <= 11; i++) 'C$i']);
  tearDownAll(report.write);

  late Directory tempRoot;
  late Directory cacheDir;
  late Directory controlDir;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('beta2-update-concurrency-');
    cacheDir = Directory(p.join(tempRoot.path, 'updates'));
    controlDir = Directory(p.join(tempRoot.path, 'control'))
      ..createSync(recursive: true);
    SelfUpdateService.updateCacheDirOverride = cacheDir;
    SelfUpdateService.windowsUpdateHelperPathOverride =
        r'C:\Program Files\Dacx\dacx-update-helper.exe';
    SelfUpdateService.windowsHelperCopyOverride = (source, dest) {
      File(dest).parent.createSync(recursive: true);
      File(dest).writeAsBytesSync(const [0]);
    };
  });

  tearDown(() {
    SelfUpdateService.updateCacheDirOverride = null;
    SelfUpdateService.windowsUpdateHelperPathOverride = null;
    SelfUpdateService.windowsHelperCopyOverride = null;
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  test('C1 same-process second service fails closed without touching the '
      'active download, spawn, or payload', () async {
    final barrier = _BarrierDownload();
    final first = _PipelineHooks(download: barrier.call);
    final firstFuture = first.service().applyWindowsUpdate(_windowsInfo());
    await barrier.started.future.timeout(const Duration(seconds: 10));

    final attemptDir = first.attemptDir;
    expect(attemptDir, isNotNull);
    final msi = File(p.join(attemptDir!, _msiName));
    expect(msi.existsSync(), isTrue);
    final bytesWhileActive = msi.readAsBytesSync();

    try {
      final second = _PipelineHooks();
      final rejected = await second.service().applyWindowsUpdate(
        _windowsInfo(),
      );
      expect(rejected.outcome, SelfUpdateOutcome.spawnFailed);
      expect(rejected.message, contains('already in progress'));
      expect(second.downloadCalls, 0);
      expect(second.fetchTextCalls, 0);
      expect(second.fetchBytesCalls, 0);
      expect(second.manifestChecks, 0);
      expect(second.spawnCalls, 0);
      expect(second.attemptDir, isNull);
      expect(msi.readAsBytesSync(), bytesWhileActive);
      expect(msi.existsSync(), isTrue);
    } finally {
      if (!barrier.proceed.isCompleted) barrier.proceed.complete();
    }

    final result = await firstFuture.timeout(const Duration(seconds: 10));
    expect(result.outcome, SelfUpdateOutcome.spawned);
    expect(first.spawnCalls, 1);
    expect(first.spawnedCommandLine, isNotNull);
    final decodedBootstrap = _decodePowerShellEncodedCommand(
      first.spawnedCommandLine!,
    );
    final helperPath = p.join(attemptDir, 'dacx-update-helper.exe');
    final escapedMsiPath = SelfUpdateService.escapePowerShellSingleQuoted(
      msi.path,
    );
    final escapedHelperPath = SelfUpdateService.escapePowerShellSingleQuoted(
      helperPath,
    );
    expect(decodedBootstrap, contains('Win32_Process'));
    expect(decodedBootstrap, contains('Invoke-CimMethod'));
    expect(decodedBootstrap, contains('--pid $pid'));
    expect(decodedBootstrap, contains('--msi "$escapedMsiPath"'));
    expect(decodedBootstrap, contains('--sha256 $_msiHash'));
    expect(decodedBootstrap, contains('"$escapedHelperPath"'));
    expect(decodedBootstrap, contains('--relaunch 1'));
    expect(msi.existsSync(), isTrue);
    expect(msi.readAsBytesSync(), bytesWhileActive);
    expect(File(helperPath).existsSync(), isTrue);
    expect(
      File(p.join(attemptDir, SelfUpdateService.windowsUpdateHandoffMarkerName))
          .existsSync(),
      isTrue,
    );
    report.pass('C1');
  });

  test('C2 a failed first attempt releases the lease, cleans only its own '
      'attempt, and a retry succeeds', () async {
    final failing = _PipelineHooks(
      download: (outFile, onProgress) async {
        await outFile.writeAsBytes(_msiBytes.sublist(0, 4));
        throw StateError('simulated network drop');
      },
    );
    final failed = await failing.service().applyWindowsUpdate(_windowsInfo());
    expect(failed.outcome, SelfUpdateOutcome.downloadFailed);
    expect(failing.attemptDir, isNotNull);
    expect(Directory(failing.attemptDir!).existsSync(), isFalse);
    expect(
      File(p.join(cacheDir.path, WindowsUpdateLease.fileName)).existsSync(),
      isTrue,
    );

    final retry = _PipelineHooks();
    final retried = await retry.service().applyWindowsUpdate(_windowsInfo());
    expect(retried.outcome, SelfUpdateOutcome.spawned);
    expect(retry.downloadCalls, 1);
    expect(retry.spawnCalls, 1);
    expect(retry.attemptDir, isNot(failing.attemptDir));
    report.pass('C2');
  });

  test('C3 cancel releases the lease, deletes its attempt, keeps progress, '
      'and a retry succeeds', () async {
    final barrier = _BarrierDownload();
    final first = _PipelineHooks(download: barrier.call);
    final progress = <SelfUpdateProgress>[];
    final service = first.service();
    final firstFuture = service.applyWindowsUpdate(
      _windowsInfo(),
      onProgress: progress.add,
    );
    await barrier.started.future.timeout(const Duration(seconds: 10));

    final attemptDir = first.attemptDir;
    expect(attemptDir, isNotNull);
    expect(service.cancelUpdate(), isTrue);
    barrier.proceed.complete();

    final cancelled = await firstFuture.timeout(const Duration(seconds: 10));
    expect(cancelled.outcome, SelfUpdateOutcome.cancelled);
    expect(progress, isNotEmpty);
    expect(progress.last.fraction, 1.0);
    expect(Directory(attemptDir!).existsSync(), isFalse);

    final retry = _PipelineHooks();
    final retried = await retry.service().applyWindowsUpdate(_windowsInfo());
    expect(retried.outcome, SelfUpdateOutcome.spawned);
    expect(retry.spawnCalls, 1);
    report.pass('C3');
  });

  test('C4 real second process holding the OS lease rejects the attempt '
      'before cleanup or any pipeline step', () async {
    // A legacy fixed-name artifact at the cache root. A normal attempt would
    // delete it during `_cleanUpdateCache`; a rejected attempt must not.
    final legacy = File(p.join(cacheDir.path, _msiName));
    legacy.parent.createSync(recursive: true);
    legacy.writeAsBytesSync(const [1, 2, 3]);

    final worker = await _startLeaseWorker(cacheDir, controlDir);
    try {
      final hooks = _PipelineHooks();
      final rejected = await hooks.service().applyWindowsUpdate(_windowsInfo());
      expect(rejected.outcome, SelfUpdateOutcome.spawnFailed);
      expect(rejected.message, contains('already in progress'));
      expect(hooks.downloadCalls, 0);
      expect(hooks.fetchTextCalls, 0);
      expect(hooks.fetchBytesCalls, 0);
      expect(hooks.manifestChecks, 0);
      expect(hooks.spawnCalls, 0);
      expect(legacy.existsSync(), isTrue);
      expect(
        File(p.join(cacheDir.path, WindowsUpdateLease.fileName)).existsSync(),
        isTrue,
      );
    } finally {
      await worker.releaseAndWait();
    }

    final retry = _PipelineHooks();
    final retried = await retry.service().applyWindowsUpdate(_windowsInfo());
    expect(retried.outcome, SelfUpdateOutcome.spawned);
    expect(legacy.existsSync(), isFalse);
    report.pass('C4');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('C5 a crashed lease holder is recovered deterministically by the OS '
      'lock release and a retry succeeds', () async {
    final worker = await _startLeaseWorker(cacheDir, controlDir);
    await worker.killAndWait();
    await _waitForLeaseRelease(cacheDir);

    final hooks = _PipelineHooks();
    final result = await hooks.service().applyWindowsUpdate(_windowsInfo());
    expect(result.outcome, SelfUpdateOutcome.spawned);
    expect(hooks.downloadCalls, 1);
    expect(hooks.spawnCalls, 1);
    expect(
      File(p.join(cacheDir.path, WindowsUpdateLease.fileName)).existsSync(),
      isTrue,
    );
    report.pass('C5');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('C6 a handoff-marked attempt keeps its MSI through a later attempt '
      'even when its epoch looks stale; only pre-handoff crash leftovers '
      'are swept', () async {
    final first = _PipelineHooks();
    final firstResult = await first.service().applyWindowsUpdate(
      _windowsInfo(),
    );
    expect(firstResult.outcome, SelfUpdateOutcome.spawned);
    final firstAttempt = first.attemptDir;
    expect(firstAttempt, isNotNull);
    final firstAttemptPath = firstAttempt!;
    final firstMsi = File(p.join(firstAttemptPath, _msiName));
    expect(firstMsi.existsSync(), isTrue);
    final firstBytes = firstMsi.readAsBytesSync();
    expect(
      File(
        p.join(
          firstAttemptPath,
          SelfUpdateService.windowsUpdateHandoffMarkerName,
        ),
      ).existsSync(),
      isTrue,
    );

    final staleStartedAtMs = DateTime.now()
        .subtract(const Duration(days: 2))
        .millisecondsSinceEpoch;
    // Simulate a clock jump or a very long update: the successful handoff
    // directory now looks stale by epoch, but its handoff marker must keep it
    // out of the sweep.
    final protectedAttempt = p.join(
      cacheDir.path,
      'attempt-$staleStartedAtMs-protected',
    );
    Directory(firstAttemptPath).renameSync(protectedAttempt);
    final protectedMsi = File(p.join(protectedAttempt, _msiName));
    final protectedHandoff = File(
      p.join(
        protectedAttempt,
        SelfUpdateService.windowsUpdateHandoffMarkerName,
      ),
    );
    expect(protectedMsi.readAsBytesSync(), firstBytes);
    expect(protectedHandoff.existsSync(), isTrue);

    // A crash before handoff leaves no marker; that pre-handoff leftover is
    // safe to reclaim.
    final crashedDir = cacheDir.createTempSync('attempt-$staleStartedAtMs-');
    File(p.join(crashedDir.path, _msiName)).writeAsBytesSync(const [9]);

    final barrier = _BarrierDownload();
    final second = _PipelineHooks(download: barrier.call);
    final secondFuture = second.service().applyWindowsUpdate(_windowsInfo());
    await barrier.started.future.timeout(const Duration(seconds: 10));

    expect(crashedDir.existsSync(), isFalse);
    expect(protectedMsi.existsSync(), isTrue);
    expect(protectedMsi.readAsBytesSync(), firstBytes);
    expect(protectedHandoff.existsSync(), isTrue);
    expect(second.attemptDir, isNotNull);
    expect(second.attemptDir, isNot(protectedAttempt));

    barrier.proceed.complete();
    final secondResult = await secondFuture.timeout(
      const Duration(seconds: 10),
    );
    expect(secondResult.outcome, SelfUpdateOutcome.spawned);
    expect(protectedMsi.existsSync(), isTrue);
    expect(protectedMsi.readAsBytesSync(), firstBytes);
    expect(protectedHandoff.existsSync(), isTrue);
    expect(
      File(p.join(protectedAttempt, 'dacx-update-helper.exe')).existsSync(),
      isTrue,
    );
    report.pass('C6');
  });

  test('C7 the lock file is stable across release and a second same-process '
      'lease is rejected until release', () async {
    final lockFile = File(p.join(cacheDir.path, WindowsUpdateLease.fileName));
    final first = await WindowsUpdateLease.tryAcquire(directory: cacheDir);
    expect(first, isNotNull);
    expect(lockFile.existsSync(), isTrue);

    final blocked = await WindowsUpdateLease.tryAcquire(directory: cacheDir);
    expect(blocked, isNull);

    await first!.release();
    expect(lockFile.existsSync(), isTrue);

    final again = await WindowsUpdateLease.tryAcquire(directory: cacheDir);
    expect(again, isNotNull);
    await again!.release();
    expect(lockFile.existsSync(), isTrue);
    report.pass('C7');
  });

  test('C8 a rejected concurrent attempt neither overwrites nor clears the '
      'pending marker', () async {
    final marker = File(p.join(cacheDir.path, 'update_pending.json'));
    marker.parent.createSync(recursive: true);
    marker.writeAsStringSync(
      '{"target_version":"0.10.0","started_at_ms":123,"channel":"beta"}',
    );
    final before = marker.readAsStringSync();

    final barrier = _BarrierDownload();
    final first = _PipelineHooks(download: barrier.call);
    final firstFuture = first.service().applyWindowsUpdate(_windowsInfo());
    await barrier.started.future.timeout(const Duration(seconds: 10));

    try {
      final second = _PipelineHooks();
      final rejected = await second.service().applyWindowsUpdate(
        _windowsInfo(),
      );
      expect(rejected.outcome, SelfUpdateOutcome.spawnFailed);
      expect(second.spawnCalls, 0);
      expect(marker.existsSync(), isTrue);
      expect(marker.readAsStringSync(), before);
    } finally {
      if (!barrier.proceed.isCompleted) barrier.proceed.complete();
    }

    final firstResult = await firstFuture.timeout(const Duration(seconds: 10));
    expect(firstResult.outcome, SelfUpdateOutcome.spawned);
    expect(marker.existsSync(), isTrue);
    expect(marker.readAsStringSync(), before);
    report.pass('C8');
  });

  testWidgets(
    'C9 triggerUpdateAction writes the pending marker only for a spawned '
    'outcome, before the injected exit',
    (tester) async {
      final marker = File(p.join(cacheDir.path, 'update_pending.json'));
      final finished = Completer<void>();
      final started = Completer<void>();
      final result = Completer<SelfUpdateResult>();
      var exitCalls = 0;
      String? markerAtExit;
      expect(marker.existsSync(), isFalse);

      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                await triggerUpdateAction(
                  context: context,
                  info: _windowsInfo(),
                  updateService: UpdateService(),
                  channelName: 'beta',
                  updateServiceFactory: () =>
                      _DelayedResultService(started, result),
                  selfUpdateSupported: true,
                  updateExit: () async {
                    exitCalls++;
                    if (marker.existsSync()) {
                      markerAtExit = marker.readAsStringSync();
                    }
                  },
                );
                if (!finished.isCompleted) finished.complete();
              },
              child: const Text('start'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('start'));
      await tester.pump();
      await tester.pump();
      expect(started.isCompleted, isTrue);
      expect(marker.existsSync(), isFalse);

      result.complete(const SelfUpdateResult(SelfUpdateOutcome.spawned));
      await tester.pumpAndSettle();
      await _realIoDelay(tester, () => finished.isCompleted);
      expect(
        finished.isCompleted,
        isTrue,
        reason: 'triggerUpdateAction did not return',
      );

      expect(exitCalls, 1);
      expect(markerAtExit, isNotNull);
      final decoded = jsonDecode(markerAtExit!) as Map<String, dynamic>;
      expect(decoded['target_version'], _fixtureVersion);
      expect(decoded['channel'], 'beta');
      expect(decoded['started_at_ms'], isA<int>());
      expect(marker.existsSync(), isTrue);
      report.pass('C9');
    },
  );

  testWidgets(
    'C10 triggerUpdateAction never overwrites or clears a foreign marker on '
    'rejected or cancelled outcomes',
    (tester) async {
      final marker = File(p.join(cacheDir.path, 'update_pending.json'));
      marker.parent.createSync(recursive: true);
      marker.writeAsStringSync(
        '{"target_version":"9.9.9","started_at_ms":7,"channel":"stable"}',
      );
      final before = marker.readAsStringSync();

      Future<void> runOutcome(SelfUpdateOutcome outcome) async {
        final finished = Completer<void>();
        var exitCalls = 0;
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  await triggerUpdateAction(
                    context: context,
                    info: _windowsInfo(),
                    updateService: UpdateService(),
                    channelName: 'beta',
                    updateServiceFactory: () => _ResultService(outcome),
                    selfUpdateSupported: true,
                    updateExit: () async {
                      exitCalls++;
                    },
                  );
                  if (!finished.isCompleted) finished.complete();
                },
                child: const Text('start'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('start'));
        await tester.pumpAndSettle();
        if (outcome == SelfUpdateOutcome.spawnFailed) {
          final l10n = lookupAppLocalizations(const Locale('en'));
          await tester.tap(find.text(l10n.actionClose));
          await tester.pumpAndSettle();
        }
        await tester.runAsync(
          () => finished.future.timeout(const Duration(seconds: 10)),
        );
        if (outcome == SelfUpdateOutcome.cancelled) {
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
        }

        expect(exitCalls, 0, reason: outcome.name);
        expect(marker.existsSync(), isTrue, reason: outcome.name);
        expect(marker.readAsStringSync(), before, reason: outcome.name);
        await tester.pumpWidget(const SizedBox.shrink());
      }

      await runOutcome(SelfUpdateOutcome.spawnFailed);
      await runOutcome(SelfUpdateOutcome.cancelled);
      report.pass('C10');
    },
  );

  test('C11 a spawn timeout after handoff retains the marked attempt, while a '
      'definitive launch failure cleans only its own attempt', () async {
    final timedOut = _PipelineHooks();
    final timedOutResult = await timedOut
        .service(
          windowsSpawn: (_, {applicationName}) async =>
              const WindowsSpawnResult(launched: true),
        )
        .applyWindowsUpdate(_windowsInfo());
    expect(timedOutResult.outcome, SelfUpdateOutcome.spawnFailed);
    expect(timedOutResult.message, 'helper bootstrap timed out');
    final timedOutAttempt = timedOut.attemptDir;
    expect(timedOutAttempt, isNotNull);
    final timedOutPath = timedOutAttempt!;
    expect(Directory(timedOutPath).existsSync(), isTrue);
    expect(
      File(
        p.join(timedOutPath, SelfUpdateService.windowsUpdateHandoffMarkerName),
      ).existsSync(),
      isTrue,
    );
    expect(File(p.join(timedOutPath, _msiName)).existsSync(), isTrue);

    final failed = _PipelineHooks();
    final failedResult = await failed
        .service(
          windowsSpawn: (_, {applicationName}) async =>
              const WindowsSpawnResult(
                launched: false,
                error: 'CreateProcessW failed',
              ),
        )
        .applyWindowsUpdate(_windowsInfo());
    expect(failedResult.outcome, SelfUpdateOutcome.spawnFailed);
    final failedAttempt = failed.attemptDir;
    expect(failedAttempt, isNotNull);
    expect(Directory(failedAttempt!).existsSync(), isFalse);
    expect(Directory(timedOutPath).existsSync(), isTrue);

    final retry = _PipelineHooks();
    final retried = await retry.service().applyWindowsUpdate(_windowsInfo());
    expect(retried.outcome, SelfUpdateOutcome.spawned);
    expect(Directory(timedOutPath).existsSync(), isTrue);
    expect(File(p.join(timedOutPath, _msiName)).existsSync(), isTrue);
    report.pass('C11');
  });
}
