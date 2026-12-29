import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:dacx/services/merging_preferences_store.dart';
import 'package:dacx/services/resume_position_store.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/storage_file_lock.dart';

import '../support/audit9_report.dart';
import '../support/temp_dir_cleanup.dart';

const _workerFlag = 'DACX_BETA2_WORKER';
const _scratchEnv = 'DACX_BETA2_SCRATCH';
const _scratchRootEnv = 'DACX_BETA2_SCRATCH_ROOT';
const _scratchTokenEnv = 'DACX_BETA2_SCRATCH_TOKEN';
const _scenarioEnv = 'DACX_BETA2_SCENARIO';
const _targetEnv = 'DACX_BETA2_TARGET';
const _lockDirEnv = 'DACX_BETA2_LOCK_DIR';
const _workerTimeout = Timeout(Duration(minutes: 3));

class _Beta2StorageReport extends Audit9Report {
  _Beta2StorageReport()
    : super(
        'storage',
        expectedIds: [
          'S1',
          'S2',
          'S3',
          'S4',
          'S5',
          'S6',
          'S7',
          'S8',
          'S9',
          'S10',
          'S11',
          'S12',
          'S13',
          'S14',
        ],
      );

  @override
  String get filePrefix => 'beta2';

  @override
  String get schemaId => 'dacx.e2e.beta2-storage.v1';

  @override
  Map<String, Object?> toJson() {
    final base = super.toJson();
    final passed = (base['passed'] as List).cast<String>().toSet();
    return <String, Object?>{
      'version': '1.1.0-beta.2',
      ...base,
      'results': <String, String>{
        for (final id in expectedIds)
          id: passed.contains(id) ? 'passed' : 'missing',
      },
    };
  }
}

class _CountingStore extends InMemorySharedPreferencesStore {
  _CountingStore(Map<String, Object> seed)
    : super.withData({
        for (final entry in seed.entries) 'flutter.${entry.key}': entry.value,
      });

  final List<String> writes = <String>[];

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    writes.add(key.replaceFirst('flutter.', ''));
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) {
    writes.add(key.replaceFirst('flutter.', ''));
    return super.remove(key);
  }
}

class _FlakyResumeStore implements ResumePositionStore {
  _FlakyResumeStore(this.inner);

  final FileResumePositionStore inner;
  int failSaves = 0;
  bool failClear = false;

  @override
  Map<String, ResumeEntry> load() => inner.load();

  @override
  Future<Map<String, ResumeEntry>> save(
    Map<String, ResumeEntry> entries, {
    Set<String> removed = const {},
  }) async {
    if (failSaves > 0) {
      failSaves--;
      throw const FileSystemException('injected resume save failure');
    }
    return inner.save(entries, removed: removed);
  }

  @override
  Future<Map<String, ResumeEntry>> touch(
    Map<String, ResumeEntry> entries,
  ) async {
    if (failSaves > 0) {
      failSaves--;
      throw const FileSystemException('injected resume touch failure');
    }
    return inner.touch(entries);
  }

  @override
  Future<void> clear() async {
    if (failClear) {
      throw const FileSystemException('injected resume clear failure');
    }
    return inner.clear();
  }
}

class _ControlledResumeStore implements ResumePositionStore {
  _ControlledResumeStore(this.inner);

  final FileResumePositionStore inner;
  Completer<void>? saveGate;
  Completer<void>? saveBlocked;
  int failNextSave = 0;

  Future<void> _waitForGate() async {
    final gate = saveGate;
    if (gate == null) return;
    // Keep the gate reachable until the save resumes so the owning test can
    // release it after waiting for [saveBlocked].
    if (!(saveBlocked?.isCompleted ?? true)) saveBlocked!.complete();
    await gate.future;
    if (identical(saveGate, gate)) saveGate = null;
  }

  void _maybeFailSave() {
    if (failNextSave > 0) {
      failNextSave--;
      throw const FileSystemException('controlled resume save failure');
    }
  }

  @override
  Map<String, ResumeEntry> load() => inner.load();

  @override
  Future<Map<String, ResumeEntry>> save(
    Map<String, ResumeEntry> entries, {
    Set<String> removed = const {},
  }) async {
    await _waitForGate();
    _maybeFailSave();
    return inner.save(entries, removed: removed);
  }

  @override
  Future<Map<String, ResumeEntry>> touch(
    Map<String, ResumeEntry> entries,
  ) async {
    await _waitForGate();
    _maybeFailSave();
    return inner.touch(entries);
  }

  @override
  Future<void> clear() async {
    await _waitForGate();
    return inner.clear();
  }
}

class _DefaultTouchResumeStore extends ResumePositionStore {
  _DefaultTouchResumeStore(this.inner);

  final FileResumePositionStore inner;

  @override
  Map<String, ResumeEntry> load() => inner.load();

  @override
  Future<Map<String, ResumeEntry>> save(
    Map<String, ResumeEntry> entries, {
    Set<String> removed = const {},
  }) => inner.save(entries, removed: removed);

  @override
  Future<void> clear() => inner.clear();
}

class _RunningWorker {
  _RunningWorker(this.process, this.stdout, this.stderr);

  final Process process;
  final Future<String> stdout;
  final Future<String> stderr;

  Future<({int code, String out, String err})> finish() async {
    final code = await process.exitCode;
    return (code: code, out: await stdout, err: await stderr);
  }
}

late Directory _dir;
late Directory _lockDir;
late String _scratchToken;
late SharedPreferencesStorePlatform _previousPlatform;

Directory get _dataDir {
  final dir = Directory(p.join(_dir.path, 'data'));
  dir.createSync(recursive: true);
  return dir;
}

void _signal(String name) {
  File(p.join(_dir.path, name)).writeAsStringSync('1');
}

Future<void> _waitFor(
  String name, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final marker = File(p.join(_dir.path, name));
  final deadline = DateTime.now().add(timeout);
  while (!marker.existsSync()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for $name', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

String _dartExecutable() {
  final override = Platform.environment['DACX_E2E_DART'];
  if (override != null && File(override).existsSync()) return override;

  String? candidateAt(String root) {
    final executable = Platform.isWindows ? 'dart.exe' : 'dart';
    final file = File(
      p.join(root, 'bin', 'cache', 'dart-sdk', 'bin', executable),
    );
    return file.existsSync() ? file.path : null;
  }

  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final found = candidateAt(flutterRoot);
    if (found != null) return found;
  }

  final resolved = File(Platform.resolvedExecutable);
  if (p.basenameWithoutExtension(resolved.path) == 'dart' &&
      resolved.existsSync()) {
    return resolved.path;
  }
  var directory = resolved.parent;
  while (true) {
    final found = candidateAt(directory.path);
    if (found != null) return found;
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }

  try {
    final lookup = Process.runSync(Platform.isWindows ? 'where' : 'which', [
      'dart',
    ]);
    if (lookup.exitCode == 0) {
      final line = const LineSplitter()
          .convert(lookup.stdout.toString())
          .firstWhere((value) => value.trim().isNotEmpty, orElse: () => '');
      if (line.isNotEmpty && File(line).existsSync()) return line;
    }
  } on ProcessException {
    // Fall through to the explicit error below.
  }
  throw StateError(
    'Dart SDK not found for separate-process storage tests. '
    'Set DACX_E2E_DART to the dart executable.',
  );
}

Future<_RunningWorker> _startWorker(
  String scenario,
  Map<String, String> extraEnvironment,
) {
  final dart = _dartExecutable();
  final repository = Directory.current.path;
  return Process.start(
    dart,
    [
      '--packages=${p.join(repository, '.dart_tool', 'package_config.json')}',
      p.join(repository, 'test', 'support', 'beta2_storage_worker.dart'),
    ],
    workingDirectory: repository,
    environment: <String, String>{
      ...Platform.environment,
      _workerFlag: '1',
      _scratchEnv: _dir.path,
      _scratchRootEnv: Directory.systemTemp.path,
      _scratchTokenEnv: _scratchToken,
      _scenarioEnv: scenario,
      _lockDirEnv: _lockDir.path,
      ...extraEnvironment,
    },
  ).then(
    (process) => _RunningWorker(
      process,
      process.stdout.transform(utf8.decoder).join(),
      process.stderr.transform(utf8.decoder).join(),
    ),
  );
}

Future<Map<String, Object?>> _finishWorker(
  _RunningWorker worker,
  String scenario, {
  String? role,
}) async {
  final result = await worker.finish();
  expect(
    result.code,
    0,
    reason:
        'worker $scenario failed\nstdout:\n${result.out}\nstderr:\n${result.err}',
  );
  final name = role == null ? scenario : '$scenario-$role';
  final file = File(p.join(_dir.path, 'result-$name.json'));
  expect(file.existsSync(), isTrue, reason: 'no result for $scenario');
  final decoded = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  expect(decoded['ok'], isTrue, reason: '${decoded['error']}');
  return decoded;
}

Future<SettingsService> _mockSettings(
  Map<String, Object> initial, {
  ResumePositionStore? resumeStore,
}) async {
  SharedPreferences.setMockInitialValues(initial);
  SharedPreferences.resetStatic();
  final settings = SettingsService(
    await SharedPreferences.getInstance(),
    resumeStore: resumeStore,
  );
  addTearDown(settings.dispose);
  return settings;
}

List<String> _fileNames(Directory dir) =>
    dir
        .listSync()
        .whereType<File>()
        .map((file) => p.basename(file.path))
        .toList()
      ..sort();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = _Beta2StorageReport();
  tearDownAll(report.write);

  setUp(() {
    _dir = Directory.systemTemp.createTempSync('dacx-beta2-storage-');
    _scratchToken = '$pid-${DateTime.now().microsecondsSinceEpoch}';
    File(p.join(_dir.path, '.dacx-beta2-scratch'))
        .writeAsStringSync(_scratchToken);
    _lockDir = Directory(p.join(_dir.path, 'locks'))..createSync();
    _previousPlatform = SharedPreferencesStorePlatform.instance;
  });

  tearDown(() async {
    SharedPreferencesStorePlatform.instance = _previousPlatform;
    SharedPreferences.resetStatic();
    await deleteTempDir(_dir);
  });

  test(
    'S1 different TMPDIR processes contend through the adjacent lock',
    () async {
      final target = File(p.join(_dataDir.path, 'shared_preferences.json'));
      final holderTemp = Directory(p.join(_dir.path, 'holder-tmp'))
        ..createSync();
      final writerTemp = Directory(p.join(_dir.path, 'writer-tmp'))
        ..createSync();
      // These alternate temp roots are children of the shared scratch. Worker
      // validation must use DACX_BETA2_SCRATCH_ROOT, not child systemTemp.
      Map<String, String> splitTemp(Directory temp) => {
        'TMPDIR': temp.path,
        'TMP': temp.path,
        'TEMP': temp.path,
        _lockDirEnv: '',
      };

      final holder = await _startWorker('prefs-holder', {
        _targetEnv: target.path,
        ...splitTemp(holderTemp),
      });
      await _waitFor('a-held');
      final writer = await _startWorker('prefs-writer', {
        _targetEnv: target.path,
        ...splitTemp(writerTemp),
      });
      await _finishWorker(writer, 'prefs-writer');
      await _finishWorker(holder, 'prefs-holder');

      final decoded =
          jsonDecode(target.readAsStringSync()) as Map<String, Object?>;
      expect(decoded['flutter.a'], 'a');
      expect(decoded['flutter.b'], 'b');

      final bulkA = await _startWorker('prefs-bulk-writer', {
        _targetEnv: target.path,
        'DACX_BETA2_PREFIX': 'c',
        'DACX_BETA2_ROLE': 'c',
        ...splitTemp(holderTemp),
      });
      final bulkB = await _startWorker('prefs-bulk-writer', {
        _targetEnv: target.path,
        'DACX_BETA2_PREFIX': 'd',
        'DACX_BETA2_ROLE': 'd',
        ...splitTemp(writerTemp),
      });
      _signal('bulk-start');
      await _finishWorker(bulkA, 'prefs-bulk-writer', role: 'c');
      await _finishWorker(bulkB, 'prefs-bulk-writer', role: 'd');
      final merged =
          jsonDecode(target.readAsStringSync()) as Map<String, Object?>;
      for (var i = 0; i < 10; i++) {
        expect(merged['flutter.c$i'], 'c$i');
        expect(merged['flutter.d$i'], 'd$i');
      }
      expect(merged['flutter.a'], 'a');
      expect(merged['flutter.b'], 'b');
      expect(_fileNames(_dataDir), [
        'shared_preferences.json',
        'shared_preferences.json.lock',
      ]);
      final lockFile = File(StorageFileLock.lockFilePath(target.path));
      expect(lockFile.existsSync(), isTrue);
      expect(
        p.basename(lockFile.path),
        '${p.basename(target.path)}.lock',
        reason: 'default lock must live next to the target, not in TMPDIR',
      );
      report.pass('S1');
    },
    timeout: _workerTimeout,
  );

  test(
    'S2 same-process writes serialize and legacy recovery is unchanged',
    () async {
      final target = File(p.join(_dataDir.path, 'shared_preferences.json'));
      target.writeAsStringSync(jsonEncode({'flutter.playback_volume': 42.0}));
      final store = MergingPreferencesStore(storeFile: () async => target);
      final writes = <Future<bool>>[];
      for (var i = 0; i < 10; i++) {
        writes.add(store.setValue('String', 'flutter.file$i', '$i'));
        writes.add(store.setValue('String', 'flutter.same', '$i'));
      }
      expect(await Future.wait(writes), everyElement(isTrue));
      final all = await store.getAll();
      expect(all['flutter.playback_volume'], 42.0);
      for (var i = 0; i < 10; i++) {
        expect(all['flutter.file$i'], '$i');
      }
      expect(all['flutter.same'], '9');
      expect(_fileNames(_dataDir), [
        'shared_preferences.json',
        'shared_preferences.json.lock',
      ]);
      expect(
        File(StorageFileLock.lockFilePath(target.path)).existsSync(),
        isTrue,
      );

      await store.getAll();
      target.writeAsStringSync('{"flutter.playback_volume": ');
      await expectLater(store.getAll(), throwsA(isA<FormatException>()));
      expect(await store.setValue('String', 'flutter.repaired', 'yes'), isTrue);
      final repaired =
          jsonDecode(target.readAsStringSync()) as Map<String, Object?>;
      expect(repaired['flutter.playback_volume'], 42.0);
      expect(repaired['flutter.repaired'], 'yes');
      expect(
        File(StorageFileLock.lockFilePath(target.path)).existsSync(),
        isTrue,
        reason: 'replacing the data file must not remove the sidecar',
      );
      report.pass('S2');
    },
    timeout: _workerTimeout,
  );

  test(
    'S3 separate processes save different resume keys at one barrier',
    () async {
      final target = File(p.join(_dataDir.path, 'resume_positions.json'));
      final first = await _startWorker('resume-writer', {
        _targetEnv: target.path,
        'DACX_BETA2_PREFIX': 'a',
        'DACX_BETA2_ROLE': 'a',
      });
      final second = await _startWorker('resume-writer', {
        _targetEnv: target.path,
        'DACX_BETA2_PREFIX': 'b',
        'DACX_BETA2_ROLE': 'b',
      });
      _signal('start');
      final firstResult = await _finishWorker(
        first,
        'resume-writer',
        role: 'a',
      );
      final secondResult = await _finishWorker(
        second,
        'resume-writer',
        role: 'b',
      );
      expect(firstResult['keys'], isNotEmpty);
      expect(secondResult['keys'], isNotEmpty);
      final merged = FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      ).load();
      expect(merged.length, 40);
      expect(merged.keys.where((key) => key.contains('/m/a')), hasLength(20));
      expect(merged.keys.where((key) => key.contains('/m/b')), hasLength(20));
      report.pass('S3');
    },
    timeout: _workerTimeout,
  );

  test(
    'S4 failed migration keeps legacy data, retries, and survives restart',
    () async {
      final blocked = File(p.join(_dataDir.path, 'blocked'));
      blocked.writeAsStringSync('not a directory');
      final resumePath = p.join(blocked.path, 'resume_positions.json');
      final flaky = _FlakyResumeStore(
        FileResumePositionStore(resumePath, lockDirectory: _lockDir.path),
      )..failSaves = 2;
      final legacy = jsonEncode({
        '/m/old.mp3': {'p': 61000, 't': 3},
      });
      final settings = await _mockSettings({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'resume_playback_enabled': true,
        'resume_positions_v2': legacy,
      }, resumeStore: flaky);

      await settings.flushResumePositions();
      expect(
        settings.resumePersistenceError,
        isNotNull,
        reason: 'failed migration must be observable',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('resume_positions_v2'), legacy);
      expect(settings.resumePositionFor('/m/old.mp3'), 61000);

      settings.saveResumePosition('/m/new.mp3', 9000);
      blocked.deleteSync();
      flaky.failSaves = 0;
      await settings.flushResumePositions();
      expect(settings.resumePersistenceError, isNull);
      expect(prefs.containsKey('resume_positions_v2'), isFalse);
      expect(File(resumePath).existsSync(), isTrue);
      final stored = FileResumePositionStore(
        resumePath,
        lockDirectory: _lockDir.path,
      ).load();
      expect(stored.keys, containsAll(['/m/old.mp3', '/m/new.mp3']));
      expect(stored['/m/new.mp3']?.positionMs, 9000);

      final restarted = SettingsService(
        prefs,
        resumeStore: FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ),
      );
      addTearDown(restarted.dispose);
      expect(restarted.resumePositionFor('/m/old.mp3'), 61000);
      expect(restarted.resumePositionFor('/m/new.mp3'), 9000);
      expect(prefs.containsKey('resume_positions_v2'), isFalse);
      report.pass('S4');
    },
    timeout: _workerTimeout,
  );

  test(
    'S5 clear waits for an in-flight save and later saves land after it',
    () async {
      final target = File(p.join(_dataDir.path, 'resume_positions.json'));
      final held = Completer<void>();
      final release = Completer<void>();
      final hold = StorageFileLock.withLock(target.path, () async {
        held.complete();
        await release.future;
      });
      await held.future;

      final settings = await _mockSettings({
        'settings_schema_version': SettingsService.currentSchemaVersion,
      }, resumeStore: FileResumePositionStore(target.path));
      settings.saveResumePosition('/m/inflight.mp3', 45000);
      final flush = settings.flushResumePositions();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      settings.clearAllResumePositions();
      release.complete();
      await hold;
      await flush;
      expect(settings.resumeClearPending, isFalse);
      expect(FileResumePositionStore(target.path).load(), isEmpty);
      expect(
        File(StorageFileLock.lockFilePath(target.path)).existsSync(),
        isTrue,
        reason: 'clearing the data file must not remove the lock sidecar',
      );

      settings.saveResumePosition('/m/after.mp3', 61000);
      await settings.flushResumePositions();
      final after = FileResumePositionStore(target.path).load();
      expect(after.keys, ['/m/after.mp3']);
      expect(_fileNames(_dataDir), [
        'resume_positions.json',
        'resume_positions.json.lock',
      ]);
      report.pass('S5');
    },
    timeout: _workerTimeout,
  );

  test(
    'S6 a stale window cannot resurrect history cleared by another',
    () async {
      final target = File(p.join(_dataDir.path, 'resume_positions.json'));
      final shared = FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      );
      await shared.save({
        '/m/a.mp3': const ResumeEntry(positionMs: 40000, lastAccessMs: 1),
        '/m/b.mp3': const ResumeEntry(positionMs: 50000, lastAccessMs: 2),
      });

      SharedPreferences.setMockInitialValues({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'resume_playback_enabled': true,
      });
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final stale = SettingsService(
        prefs,
        resumeStore: FileResumePositionStore(
          target.path,
          lockDirectory: _lockDir.path,
        ),
      );
      final clearing = SettingsService(
        prefs,
        resumeStore: FileResumePositionStore(
          target.path,
          lockDirectory: _lockDir.path,
        ),
      );
      addTearDown(stale.dispose);
      addTearDown(clearing.dispose);

      expect(stale.resumePositionFor('/m/a.mp3'), 40000);
      expect(clearing.resumePositionFor('/m/a.mp3'), 40000);
      clearing.clearAllResumePositions();
      await clearing.flushResumePositions();
      expect(
        FileResumePositionStore(
          target.path,
          lockDirectory: _lockDir.path,
        ).load(),
        isEmpty,
      );

      stale.saveResumePosition('/m/c.mp3', 5000);
      await stale.flushResumePositions();
      final stored = FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      ).load();
      expect(stored.keys, ['/m/c.mp3']);
      expect(stored['/m/a.mp3'], isNull);
      expect(stored['/m/b.mp3'], isNull);
      report.pass('S6');
    },
    timeout: _workerTimeout,
  );

  test(
    'S7 a separate stale process touches a cleared key without reinserting it',
    () async {
      final target = File(p.join(_dataDir.path, 'resume_positions.json'));
      final store = FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      );
      await store.save({
        '/m/a.mp3': const ResumeEntry(positionMs: 40000, lastAccessMs: 1),
        '/m/b.mp3': const ResumeEntry(positionMs: 50000, lastAccessMs: 2),
      });
      final worker = await _startWorker('resume-stale', {
        _targetEnv: target.path,
        'DACX_BETA2_STALE_KEY': '/m/a.mp3',
        'DACX_BETA2_FRESH_KEY': '/m/c.mp3',
      });
      await _waitFor('stale-loaded');
      await store.clear();
      _signal('clear-done');
      final result = await _finishWorker(worker, 'resume-stale');
      expect(result['keys'], ['/m/c.mp3']);
      final stored = store.load();
      expect(stored.keys, ['/m/c.mp3']);
      report.pass('S7');
    },
    timeout: _workerTimeout,
  );

  test('S8 clear failure is observable, keeps data, and retries', () async {
    final target = File(p.join(_dataDir.path, 'resume_positions.json'));
    final flaky = _FlakyResumeStore(
      FileResumePositionStore(target.path, lockDirectory: _lockDir.path),
    );
    final settings = await _mockSettings({
      'settings_schema_version': SettingsService.currentSchemaVersion,
    }, resumeStore: flaky);
    settings.saveResumePosition('/m/a.mp3', 45000);
    await settings.flushResumePositions();
    expect(
      FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      ).load().keys,
      ['/m/a.mp3'],
    );

    flaky.failClear = true;
    settings.clearAllResumePositions();
    await settings.flushResumePositions();
    expect(settings.resumeClearPending, isTrue);
    expect(settings.resumePersistenceError, isNotNull);
    expect(
      FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      ).load().keys,
      ['/m/a.mp3'],
      reason: 'a failed clear must not silently drop the old data',
    );

    flaky.failClear = false;
    await settings.flushResumePositions();
    expect(settings.resumeClearPending, isFalse);
    expect(settings.resumePersistenceError, isNull);
    expect(
      FileResumePositionStore(target.path, lockDirectory: _lockDir.path).load(),
      isEmpty,
    );
    report.pass('S8');
  });

  test('S9 debounce and exit flush behavior is preserved', () async {
    final store = _CountingStore({
      'settings_schema_version': SettingsService.currentSchemaVersion,
    });
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    final settings = SettingsService(await SharedPreferences.getInstance());
    addTearDown(settings.dispose);

    fakeAsync((async) {
      settings.saveResumePosition('/m/a.mp3', 1000);
      async.elapse(const Duration(milliseconds: 799));
      expect(store.writes, isEmpty);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(store.writes, ['resume_positions_v2']);

      settings.saveResumePosition('/m/b.mp3', 2000);
      var done = false;
      unawaited(settings.flushPendingWrites().then((_) => done = true));
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(store.writes, ['resume_positions_v2', 'resume_positions_v2']);
      async.elapse(const Duration(seconds: 1));
      expect(store.writes, hasLength(2));
    });
    expect(
      ResumePositionStore.decode(
        (await SharedPreferences.getInstance()).getString(
          'resume_positions_v2',
        ),
      ).keys,
      containsAll(['/m/a.mp3', '/m/b.mp3']),
    );
    report.pass('S9');
  });

  test('S11 a newer removal survives a failed save requeue', () async {
    final target = File(p.join(_dataDir.path, 'resume_positions.json'));
    final controlled = _ControlledResumeStore(
      FileResumePositionStore(target.path, lockDirectory: _lockDir.path),
    );
    final settings = await _mockSettings({
      'settings_schema_version': SettingsService.currentSchemaVersion,
      'resume_playback_enabled': true,
    }, resumeStore: controlled);

    settings.saveResumePosition('/m/keep.mp3', 1000);
    settings.saveResumePosition('/m/victim.mp3', 2000);
    await settings.flushResumePositions();
    expect(
      FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      ).load().keys,
      containsAll(['/m/keep.mp3', '/m/victim.mp3']),
    );

    controlled.saveGate = Completer<void>();
    controlled.saveBlocked = Completer<void>();
    controlled.failNextSave = 1;
    settings.saveResumePosition('/m/victim.mp3', 2222);
    settings.saveResumePosition('/m/keep.mp3', 1111);
    final flush = settings.flushResumePositions();
    await controlled.saveBlocked!.future;
    settings.saveResumePosition('/m/victim.mp3', null);
    controlled.saveGate!.complete();
    await flush;
    expect(settings.resumePersistenceError, isNotNull);

    await settings.flushResumePositions();
    final stored = FileResumePositionStore(
      target.path,
      lockDirectory: _lockDir.path,
    ).load();
    expect(
      stored['/m/victim.mp3'],
      isNull,
      reason: 'the newer removal must win over the failed save snapshot',
    );
    expect(stored['/m/keep.mp3']?.positionMs, 1111);
    report.pass('S11');
  }, timeout: _workerTimeout);

  test(
    'S12 a clear arriving during a failed save still clears on retry',
    () async {
      final target = File(p.join(_dataDir.path, 'resume_positions.json'));
      final controlled = _ControlledResumeStore(
        FileResumePositionStore(target.path, lockDirectory: _lockDir.path),
      );
      final settings = await _mockSettings({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'resume_playback_enabled': true,
      }, resumeStore: controlled);

      settings.saveResumePosition('/m/keep.mp3', 1000);
      await settings.flushResumePositions();
      controlled.saveGate = Completer<void>();
      controlled.saveBlocked = Completer<void>();
      controlled.failNextSave = 1;
      settings.saveResumePosition('/m/keep.mp3', 2222);
      final flush = settings.flushResumePositions();
      await controlled.saveBlocked!.future;
      settings.clearAllResumePositions();
      controlled.saveGate!.complete();
      await flush;
      expect(settings.resumePersistenceError, isNotNull);
      expect(settings.resumeClearPending, isTrue);

      await settings.flushResumePositions();
      expect(settings.resumeClearPending, isFalse);
      expect(
        FileResumePositionStore(
          target.path,
          lockDirectory: _lockDir.path,
        ).load(),
        isEmpty,
        reason: 'pre-clear saves must not be replayed after the clear',
      );
      report.pass('S12');
    },
    timeout: _workerTimeout,
  );

  test(
    'S13 touch preserves the current disk position and timestamp ordering',
    () async {
      final target = File(p.join(_dataDir.path, 'resume_touch.json'));
      final inner = FileResumePositionStore(
        target.path,
        lockDirectory: _lockDir.path,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await inner.save({
        '/m/file.mp3': ResumeEntry(
          positionMs: 10000,
          lastAccessMs: now - 20000,
        ),
        '/m/file-gone.mp3': ResumeEntry(
          positionMs: 5000,
          lastAccessMs: now - 30000,
        ),
      });
      await inner.save(
        {
          '/m/file.mp3': ResumeEntry(
            positionMs: 45000,
            lastAccessMs: now - 10000,
          ),
        },
        removed: {'/m/file-gone.mp3'},
      );

      final defaultTouch = _DefaultTouchResumeStore(inner);
      await defaultTouch.touch({
        '/m/file.mp3': ResumeEntry(positionMs: 10000, lastAccessMs: now + 1000),
        '/m/file-gone.mp3': ResumeEntry(
          positionMs: 5000,
          lastAccessMs: now + 1000,
        ),
      });
      var disk = inner.load();
      expect(
        disk['/m/file.mp3']?.positionMs,
        45000,
        reason: 'default touch must keep the disk position',
      );
      expect(disk['/m/file.mp3']?.lastAccessMs, now + 1000);
      expect(disk.containsKey('/m/file-gone.mp3'), isFalse);

      await inner.touch({
        '/m/file.mp3': ResumeEntry(positionMs: 10000, lastAccessMs: now + 2000),
        '/m/file-gone.mp3': ResumeEntry(
          positionMs: 5000,
          lastAccessMs: now + 2000,
        ),
      });
      disk = inner.load();
      expect(
        disk['/m/file.mp3']?.positionMs,
        45000,
        reason: 'file touch must keep the disk position',
      );
      expect(disk['/m/file.mp3']?.lastAccessMs, now + 2000);
      expect(disk.containsKey('/m/file-gone.mp3'), isFalse);

      SharedPreferences.setMockInitialValues({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'resume_playback_enabled': true,
      });
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final prefsStore = PrefsResumePositionStore(prefs);
      await prefsStore.save({
        '/m/prefs.mp3': ResumeEntry(
          positionMs: 10000,
          lastAccessMs: now - 20000,
        ),
        '/m/prefs-gone.mp3': ResumeEntry(
          positionMs: 5000,
          lastAccessMs: now - 30000,
        ),
      });
      final settings = SettingsService(prefs);
      addTearDown(settings.dispose);
      // Both reads leave a touch waiting that the save below makes stale.
      expect(settings.resumePositionFor('/m/prefs.mp3'), 10000);
      expect(settings.resumePositionFor('/m/prefs-gone.mp3'), 5000);
      await prefsStore.save(
        {
          '/m/prefs.mp3': ResumeEntry(
            positionMs: 45000,
            lastAccessMs: now - 10000,
          ),
        },
        removed: {'/m/prefs-gone.mp3'},
      );
      await settings.flushResumePositions();
      final prefsDisk = prefsStore.load();
      expect(
        prefsDisk['/m/prefs.mp3']?.positionMs,
        45000,
        reason: 'a stale service touch must not roll the position back',
      );
      expect(prefsDisk['/m/prefs.mp3']!.lastAccessMs, greaterThan(now - 10000));
      expect(prefsDisk.containsKey('/m/prefs-gone.mp3'), isFalse);
      report.pass('S13');
    },
    timeout: _workerTimeout,
  );

  test(
    'S14 lock queue folds case aliases but keeps stable sidecar paths',
    () async {
      final caseDir = Directory(p.join(_dir.path, 'case-alias'))..createSync();
      final upperTarget = p.join(caseDir.path, 'Target.json');
      final lowerTarget = p.join(caseDir.path, 'target.json');
      final upperLock = File(StorageFileLock.lockFilePath(upperTarget))
        ..writeAsStringSync('');
      final lowerLockPath = StorageFileLock.lockFilePath(lowerTarget);
      File(lowerLockPath).writeAsStringSync('');
      final caseInsensitive = FileSystemEntity.identicalSync(
        upperLock.path,
        lowerLockPath,
      );

      if (Platform.isMacOS || Platform.isWindows) {
        expect(
          StorageFileLock.queueKeyForPath(upperLock.path),
          StorageFileLock.queueKeyForPath(lowerLockPath),
        );
      }

      if (caseInsensitive && (Platform.isMacOS || Platform.isWindows)) {
        final held = Completer<void>();
        final release = Completer<void>();
        final hold = StorageFileLock.withLock(upperTarget, () async {
          held.complete();
          await release.future;
        });
        await held.future;
        var secondEntered = false;
        final second = StorageFileLock.withLock(lowerTarget, () async {
          secondEntered = true;
        });
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          secondEntered,
          isFalse,
          reason: 'case aliases of one sidecar must share the process queue',
        );
        release.complete();
        await hold;
        await second;
        expect(secondEntered, isTrue);
      }

      final realParent = Directory(p.join(_dir.path, 'real-parent'))
        ..createSync();
      final aliasParent = p.join(_dir.path, 'alias-parent');
      var aliasCreated = false;
      try {
        Link(aliasParent).createSync(realParent.path);
        aliasCreated = true;
      } catch (_) {
        // Windows may require privileges; the case-fold seam still ran.
      }
      if (aliasCreated) {
        final realTarget = p.join(realParent.path, 'data.json');
        final aliasTarget = p.join(aliasParent, 'data.json');
        expect(
          StorageFileLock.lockFilePath(realTarget),
          StorageFileLock.lockFilePath(aliasTarget),
        );
      }
      report.pass('S14');
    },
    timeout: _workerTimeout,
  );

  test('S10 legacy, corrupt, and wrong-typed resume data stays safe', () async {
    final target = File(p.join(_dataDir.path, 'resume_positions.json'));
    target.writeAsStringSync(
      jsonEncode({
        'entries': {
          '/m/legacy.mp3': {'p': 12000, 't': 4},
          '/m/bad.mp3': {'p': 'bad', 't': 5},
        },
      }),
    );
    final store = FileResumePositionStore(
      target.path,
      lockDirectory: _lockDir.path,
    );
    expect(store.load().keys, ['/m/legacy.mp3']);

    target.writeAsStringSync('{"v":1,"entries":{"/m/a.mp3":{"p":');
    expect(store.load(), isEmpty);
    await store.save({
      '/m/new.mp3': const ResumeEntry(positionMs: 30000, lastAccessMs: 9),
    });
    final repaired =
        jsonDecode(target.readAsStringSync()) as Map<String, Object?>;
    expect(repaired['v'], 1);
    expect((repaired['entries'] as Map).keys, ['/m/new.mp3']);

    final settings = await _mockSettings({
      'settings_schema_version': SettingsService.currentSchemaVersion,
      'resume_playback_enabled': true,
      'resume_positions_v2': ['not-a-map'],
    });
    expect(settings.resumePositionFor('/m/anything.mp3'), isNull);
    report.pass('S10');
  });
}
