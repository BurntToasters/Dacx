import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/services/merging_preferences_store.dart';
import 'package:dacx/services/resume_position_store.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit9_report.dart';
import '../support/temp_dir_cleanup.dart';

const _workerFlag = 'DACX_BETA2_AUDIT_WORKER';
const _scratchEnv = 'DACX_BETA2_AUDIT_SCRATCH';
const _scratchRootEnv = 'DACX_BETA2_AUDIT_SCRATCH_ROOT';
const _scratchTokenEnv = 'DACX_BETA2_AUDIT_SCRATCH_TOKEN';
const _scenarioEnv = 'DACX_BETA2_AUDIT_SCENARIO';
const _targetEnv = 'DACX_BETA2_AUDIT_TARGET';
const _lockDirEnv = 'DACX_BETA2_AUDIT_LOCK_DIR';
const _workerTimeout = Timeout(Duration(minutes: 3));

class _Beta2AuditStorageReport extends Audit9Report {
  _Beta2AuditStorageReport()
    : super(
        'storage',
        expectedIds: [
          'A1',
          'A2',
          'A3',
          'A4',
          'A5',
          'A6',
          'A7',
          'A8',
          'A9',
          'A10',
          'A11',
          'A12',
          'A13',
          'A14',
          'A15',
          'A16',
          'A17',
          'A18',
          'A19',
          'A20',
          'A21',
          'A22',
          'A23',
          'A24',
          'A25',
        ],
      );

  @override
  String get filePrefix => 'beta2-audit';

  @override
  String get schemaId => 'dacx.e2e.beta2-audit-storage.v1';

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

class _FailingRemoveStore extends InMemorySharedPreferencesStore {
  _FailingRemoveStore(Map<String, Object> seed)
    : super.withData(_prefixed(seed));

  String? failRemoveKey;
  int removeFailures = 0;
  int removeAttempts = 0;

  @override
  Future<bool> remove(String key) async {
    if (key == failRemoveKey) {
      removeAttempts++;
      if (removeFailures > 0) {
        removeFailures--;
        return false;
      }
    }
    return super.remove(key);
  }
}

enum _MigrationFault { none, falseResult, throws }

class _MigrationFaultStore extends InMemorySharedPreferencesStore {
  _MigrationFaultStore(Map<String, Object> seed)
    : super.withData(_prefixed(seed));

  _MigrationFault fault = _MigrationFault.none;
  bool failClear = false;
  int destinationAttempts = 0;
  Completer<void>? destinationStarted;
  Completer<void>? destinationGate;
  bool _destinationGateUsed = false;

  void gateNextDestination() {
    destinationStarted = Completer<void>();
    destinationGate = Completer<void>();
    _destinationGateUsed = false;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.resume_positions_v2') {
      destinationAttempts++;
      final gate = destinationGate;
      if (gate != null && !_destinationGateUsed) {
        _destinationGateUsed = true;
        destinationStarted?.complete();
        await gate.future;
      }
      switch (fault) {
        case _MigrationFault.none:
          break;
        case _MigrationFault.falseResult:
          return false;
        case _MigrationFault.throws:
          throw StateError('injected migration destination failure');
      }
    }
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> clear() async {
    if (failClear) return false;
    return super.clear();
  }
}

class _GatedResetStore extends InMemorySharedPreferencesStore {
  _GatedResetStore(Map<String, Object> seed) : super.withData(_prefixed(seed));

  final Completer<void> volumeWriteStarted = Completer<void>();
  final Completer<void> volumeWriteGate = Completer<void>();
  final List<Object?> volumeWrites = <Object?>[];
  bool failClear = true;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.playback_volume') {
      volumeWrites.add(value);
      if (!volumeWriteStarted.isCompleted) volumeWriteStarted.complete();
      await volumeWriteGate.future;
      return false;
    }
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> clear() async {
    if (failClear) return false;
    return super.clear();
  }
}

class _FlakyDeferredStore extends InMemorySharedPreferencesStore {
  _FlakyDeferredStore(Map<String, Object> seed)
    : super.withData(_prefixed(seed));

  int falseWrites = 0;
  int throwWrites = 0;
  final List<Object?> volumeWrites = <Object?>[];

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.playback_volume') {
      volumeWrites.add(value);
      if (falseWrites > 0) {
        falseWrites--;
        return false;
      }
      if (throwWrites > 0) {
        throwWrites--;
        throw StateError('injected deferred settings failure');
      }
    }
    return super.setValue(valueType, key, value);
  }
}

class _ReloadFailingMergingStore extends MergingPreferencesStore {
  _ReloadFailingMergingStore({required super.storeFile, super.lockDirectory});

  bool failReload = false;

  @override
  Future<Map<String, Object>> getAll() {
    if (failReload) {
      throw const FormatException('injected prefs reload failure');
    }
    return super.getAll();
  }
}

class _GatedRecentsWriteStore extends InMemorySharedPreferencesStore {
  _GatedRecentsWriteStore(Map<String, Object> seed)
    : super.withData(_prefixed(seed));

  final Completer<void> recentsWriteStarted = Completer<void>();
  final Completer<void> recentsWriteGate = Completer<void>();
  bool gateRecents = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (gateRecents && key == 'flutter.recent_files') {
      gateRecents = false;
      if (!recentsWriteStarted.isCompleted) recentsWriteStarted.complete();
      await recentsWriteGate.future;
    }
    return super.setValue(valueType, key, value);
  }
}

class _GatedMergingStore extends MergingPreferencesStore {
  _GatedMergingStore({required super.storeFile, super.lockDirectory});

  final Completer<void> updateStarted = Completer<void>();
  final Completer<void> updateGate = Completer<void>();
  bool gateUpdate = false;
  bool clearCalledWhileUpdateBlocked = false;
  bool _updateBlocked = false;

  @override
  Future<({bool ok, Object? previous, Object? value})> updateValue(
    String key,
    Object? Function(Object? current) change,
  ) async {
    if (gateUpdate) {
      gateUpdate = false;
      _updateBlocked = true;
      if (!updateStarted.isCompleted) updateStarted.complete();
      await updateGate.future;
      _updateBlocked = false;
    }
    return super.updateValue(key, change);
  }

  @override
  Future<bool> clear() {
    if (_updateBlocked) clearCalledWhileUpdateBlocked = true;
    return super.clear();
  }
}

class _GatedClearResumeStore implements ResumePositionStore {
  _GatedClearResumeStore(this.inner);

  final FileResumePositionStore inner;
  final Completer<void> clearStarted = Completer<void>();
  final Completer<void> clearGate = Completer<void>();

  @override
  Map<String, ResumeEntry> load() => inner.load();

  @override
  Future<Map<String, ResumeEntry>> save(
    Map<String, ResumeEntry> entries, {
    Set<String> removed = const {},
  }) => inner.save(entries, removed: removed);

  @override
  Future<Map<String, ResumeEntry>> touch(Map<String, ResumeEntry> entries) =>
      inner.touch(entries);

  @override
  Future<void> clear() async {
    if (!clearStarted.isCompleted) clearStarted.complete();
    await clearGate.future;
    return inner.clear();
  }
}

class _ClearFaultStore extends InMemorySharedPreferencesStore {
  _ClearFaultStore(Map<String, Object> seed) : super.withData(_prefixed(seed));

  bool failClear = true;

  @override
  Future<bool> clear() async {
    if (failClear) return false;
    return super.clear();
  }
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

Map<String, Object> _prefixed(Map<String, Object> values) => {
  for (final entry in values.entries) 'flutter.${entry.key}': entry.value,
};

late Directory _dir;
late Directory _lockDir;
late File _file;
late String _scratchToken;
late SharedPreferencesStorePlatform _previousPlatform;

MergingPreferencesStore _store() => MergingPreferencesStore(
  storeFile: () async => _file,
  lockDirectory: _lockDir.path,
);

Future<SettingsService> _settingsOn(
  SharedPreferencesStorePlatform store,
) async {
  SharedPreferencesStorePlatform.instance = store;
  SharedPreferences.resetStatic();
  final settings = SettingsService(await SharedPreferences.getInstance());
  addTearDown(settings.dispose);
  return settings;
}

Future<void> _seedPrefs(Map<String, Object> values) async {
  final store = _store();
  for (final entry in values.entries) {
    final value = entry.value;
    final type = switch (value) {
      bool() => 'Bool',
      int() => 'Int',
      double() => 'Double',
      _ => 'String',
    };
    expect(
      await store.setValue(type, 'flutter.${entry.key}', value),
      isTrue,
      reason: 'could not seed ${entry.key}',
    );
  }
}

Map<String, Object?> _decodeObject(Object? raw) =>
    jsonDecode(raw! as String) as Map<String, Object?>;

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
      p.join(repository, 'test', 'support', 'beta2_audit_storage_worker.dart'),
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
  String scenario,
) async {
  final result = await worker.finish();
  expect(
    result.code,
    0,
    reason:
        'worker $scenario failed\nstdout:\n${result.out}\nstderr:\n${result.err}',
  );
  final file = File(p.join(_dir.path, 'result-beta2-audit-$scenario.json'));
  expect(file.existsSync(), isTrue, reason: 'no result for $scenario');
  final decoded = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  expect(decoded['ok'], isTrue, reason: '${decoded['error']}');
  return decoded;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = _Beta2AuditStorageReport();
  tearDownAll(report.write);

  setUp(() {
    _dir = Directory.systemTemp.createTempSync('dacx-beta2-audit-storage-');
    _scratchToken = '$pid-${DateTime.now().microsecondsSinceEpoch}';
    File(p.join(_dir.path, '.dacx-beta2-audit-scratch'))
        .writeAsStringSync(_scratchToken);
    _lockDir = Directory(p.join(_dir.path, 'locks'))..createSync();
    _file = File(p.join(_dir.path, 'shared_preferences.json'));
    _previousPlatform = SharedPreferencesStorePlatform.instance;
  });

  tearDown(() async {
    SharedPreferencesStorePlatform.instance = _previousPlatform;
    SharedPreferences.resetStatic();
    await deleteTempDir(_dir);
  });

  test(
    'A1 stale add after another process clears recents keeps only new path',
    () async {
      await _seedPrefs({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'recent_files': jsonEncode(['/m/a.mp4', '/m/b.mp4']),
        'file_bookmarks_v1': jsonEncode({
          '/m/a.mp4': 'cleared-bookmark',
          '/m/new.mp4': 'new-bookmark',
        }),
      });
      final settings = await _settingsOn(_store());
      expect(settings.recentFiles, ['/m/a.mp4', '/m/b.mp4']);

      final worker = await _startWorker('clear-recents', {
        _targetEnv: _file.path,
      });
      await _finishWorker(worker, 'clear-recents');
      final cleared = await _store().getAll();
      expect(cleared.containsKey('flutter.recent_files'), isFalse);

      settings.addRecentFile('/m/new.mp4');
      await settings.flushPendingWrites();

      final all = await _store().getAll();
      expect(all['flutter.recent_files'], jsonEncode(['/m/new.mp4']));
      expect(settings.recentFiles, ['/m/new.mp4']);
      final bookmarks = _decodeObject(all['flutter.file_bookmarks_v1']);
      expect(bookmarks['/m/new.mp4'], 'new-bookmark');
      expect(bookmarks.containsKey('/m/a.mp4'), isFalse);
      report.pass('A1');
    },
    timeout: _workerTimeout,
  );

  test(
    'A2 stale add merges newer disk recents, caps, and prunes bookmarks',
    () async {
      await _seedPrefs({
        'settings_schema_version': SettingsService.currentSchemaVersion,
      });
      final settings = await _settingsOn(_store());
      expect(settings.recentFiles, isEmpty);

      final diskRecents = [
        for (var i = 0; i < SettingsService.maxRecentFiles; i++) '/m/a$i.mp4',
      ];
      await _seedPrefs({
        'recent_files': jsonEncode(diskRecents),
        'file_bookmarks_v1': jsonEncode({
          '/m/a0.mp4': 'kept-bookmark',
          '/m/a19.mp4': 'dropped-bookmark',
        }),
      });

      settings.addRecentFile('/m/new.mp4');
      await settings.flushPendingWrites();

      final expected = [
        '/m/new.mp4',
        ...diskRecents.take(SettingsService.maxRecentFiles - 1),
      ];
      final all = await _store().getAll();
      expect(all['flutter.recent_files'], jsonEncode(expected));
      expect(settings.recentFiles, expected);
      final bookmarks = _decodeObject(all['flutter.file_bookmarks_v1']);
      expect(bookmarks['/m/a0.mp4'], 'kept-bookmark');
      expect(bookmarks.containsKey('/m/a19.mp4'), isFalse);
      report.pass('A2');
    },
    timeout: _workerTimeout,
  );

  test('A3 stale clear removes latest recents and their bookmarks', () async {
    await _seedPrefs({
      'settings_schema_version': SettingsService.currentSchemaVersion,
    });
    final settings = await _settingsOn(_store());
    expect(settings.recentFiles, isEmpty);

    await _seedPrefs({
      'recent_files': jsonEncode(['/m/other.mp4']),
      'file_bookmarks_v1': jsonEncode({'/m/other.mp4': 'other-bookmark'}),
    });

    settings.clearRecentFiles();
    await settings.flushPendingWrites();

    final all = await _store().getAll();
    expect(all.containsKey('flutter.recent_files'), isFalse);
    expect(all.containsKey('flutter.file_bookmarks_v1'), isFalse);
    expect(settings.recentFiles, isEmpty);
    report.pass('A3');
  });

  test(
    'A4 failed legacy resume remove is retried after cache eviction',
    () async {
      final legacy = jsonEncode({
        '/m/a.mp3': {'p': 42000, 't': 1},
      });
      final store =
          _FailingRemoveStore({
              'settings_schema_version': SettingsService.currentSchemaVersion,
              'resume_positions_v2': legacy,
            })
            ..failRemoveKey = 'flutter.resume_positions_v2'
            ..removeFailures = 1;
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final resumePath = p.join(_dir.path, 'resume_positions.json');
      final settings = SettingsService(
        prefs,
        resumeStore: FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ),
      );
      addTearDown(settings.dispose);

      await settings.flushPendingWrites();
      expect(settings.resumePersistenceError, isNotNull);
      expect(store.removeAttempts, 1);
      expect(prefs.containsKey('resume_positions_v2'), isFalse);
      expect(
        (await store.getAll()).containsKey('flutter.resume_positions_v2'),
        isTrue,
        reason: 'the failed platform remove must leave the disk key intact',
      );

      await settings.flushPendingWrites();
      expect(settings.resumePersistenceError, isNull);
      expect(store.removeAttempts, 2);
      expect(
        (await store.getAll()).containsKey('flutter.resume_positions_v2'),
        isFalse,
      );
      expect(
        FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ).load().keys,
        ['/m/a.mp3'],
      );
      report.pass('A4');
    },
    timeout: _workerTimeout,
  );

  void migrationChecks(_MigrationFault fault, String id) {
    test(
      '$id v1 migration ${fault.name} retains source until durable',
      () async {
        final legacy = jsonEncode({'/m/old.mp3': 61000, '/m/zero.mp3': 0});
        final store = _MigrationFaultStore({
          'resume_positions_v1': legacy,
          'playback_volume': 55.0,
        })..fault = fault;
        SharedPreferencesStorePlatform.instance = store;
        SharedPreferences.resetStatic();
        final prefs = await SharedPreferences.getInstance();
        final settings = SettingsService(prefs);
        addTearDown(settings.dispose);

        await settings.flushPendingWrites();
        expect(settings.schemaMigrationError, isNotNull);
        var all = await store.getAll();
        expect(all['flutter.resume_positions_v1'], legacy);
        expect(
          all.containsKey('flutter.settings_schema_version'),
          isFalse,
          reason: 'schema must not be stamped before a durable migration',
        );
        expect(
          all.containsKey('flutter.resume_positions_v2'),
          isFalse,
          reason: 'the destination write did not succeed',
        );

        store.fault = _MigrationFault.none;
        await settings.flushPendingWrites();
        expect(settings.schemaMigrationError, isNull);
        all = await store.getAll();
        expect(all.containsKey('flutter.resume_positions_v1'), isFalse);
        final upgraded = _decodeObject(all['flutter.resume_positions_v2']);
        final entry = upgraded['/m/old.mp3'] as Map;
        expect(entry['p'], 61000);
        expect(entry['t'], isA<int>());
        expect((entry['t']! as int) > 0, isTrue);
        expect(upgraded.containsKey('/m/zero.mp3'), isFalse);
        expect(
          all['flutter.settings_schema_version'],
          SettingsService.currentSchemaVersion,
        );
        report.pass(id);
      },
    );
  }

  migrationChecks(_MigrationFault.falseResult, 'A5');
  migrationChecks(_MigrationFault.throws, 'A6');

  test('A7 negative stored schema index runs from the baseline', () async {
    final legacy = jsonEncode({'/m/old.mp3': 33000});
    await _seedPrefs({
      'settings_schema_version': -1,
      'resume_positions_v1': legacy,
      'playback_volume': 55.0,
    });
    final settings = await _settingsOn(_store());

    await settings.flushPendingWrites();

    final all = await _store().getAll();
    expect(all.containsKey('flutter.resume_positions_v1'), isFalse);
    expect(
      all['flutter.settings_schema_version'],
      SettingsService.currentSchemaVersion,
    );
    final upgraded = _decodeObject(all['flutter.resume_positions_v2']);
    expect((upgraded['/m/old.mp3'] as Map?)?['p'], 33000);
    expect(settings.volume, 55.0);
    report.pass('A7');
  });

  test('A8 deferred false keeps the newest value for the next flush', () async {
    final store = _FlakyDeferredStore({
      'settings_schema_version': SettingsService.currentSchemaVersion,
    });
    final settings = await _settingsOn(store);

    settings.volume = 17;
    store.falseWrites = 1;
    await settings.flushPendingWrites();
    expect(settings.settingsPersistenceError, isNotNull);
    expect(settings.hasPendingSettingsWrites, isTrue);
    expect(
      (await store.getAll()).containsKey('flutter.playback_volume'),
      isFalse,
    );

    settings.volume = 71;
    await settings.flushPendingWrites();
    expect(settings.settingsPersistenceError, isNull);
    expect(settings.hasPendingSettingsWrites, isFalse);
    expect((await store.getAll())['flutter.playback_volume'], 71.0);
    expect(settings.volume, 71.0);
    report.pass('A8');
  }, timeout: _workerTimeout);

  test(
    'A9 deferred throw retains the value and a later flush retries it',
    () async {
      final store = _FlakyDeferredStore({
        'settings_schema_version': SettingsService.currentSchemaVersion,
      });
      final settings = await _settingsOn(store);

      settings.volume = 33;
      store.throwWrites = 1;
      await settings.flushPendingWrites();
      expect(settings.settingsPersistenceError, isNotNull);
      expect(settings.hasPendingSettingsWrites, isTrue);
      expect(
        (await store.getAll()).containsKey('flutter.playback_volume'),
        isFalse,
      );

      await settings.flushPendingWrites();
      expect(settings.settingsPersistenceError, isNull);
      expect(settings.hasPendingSettingsWrites, isFalse);
      expect((await store.getAll())['flutter.playback_volume'], 33.0);
      report.pass('A9');
    },
    timeout: _workerTimeout,
  );

  void legacyFileMigrationChecks(String id, Map<String, Object> seed) {
    test(
      '$id legacy v1 reaches the file store on first play and restart',
      () async {
        final legacy = jsonEncode({'/m/old.mp3': 61000, '/m/zero.mp3': 0});
        final store = _MigrationFaultStore({
          ...seed,
          'resume_positions_v1': legacy,
          'playback_volume': 55.0,
        });
        SharedPreferencesStorePlatform.instance = store;
        SharedPreferences.resetStatic();
        final prefs = await SharedPreferences.getInstance();
        final resumePath = p.join(_dir.path, 'resume_positions.json');
        final fileStore = FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        );
        final settings = SettingsService(prefs, resumeStore: fileStore);
        addTearDown(settings.dispose);

        expect(
          settings.resumePositionFor('/m/old.mp3'),
          61000,
          reason: 'first play must see legacy v1 before any flush',
        );
        await settings.flushPendingWrites();

        final migrated = FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ).load();
        expect(migrated['/m/old.mp3']?.positionMs, 61000);
        expect(migrated.containsKey('/m/zero.mp3'), isFalse);
        expect(prefs.containsKey('resume_positions_v1'), isFalse);
        expect(
          prefs.containsKey('resume_positions_v2'),
          isFalse,
          reason: 'the file-store migration must release the legacy prefs key',
        );
        expect(
          prefs.getInt('settings_schema_version'),
          SettingsService.currentSchemaVersion,
        );

        final restarted = SettingsService(
          prefs,
          resumeStore: FileResumePositionStore(
            resumePath,
            lockDirectory: _lockDir.path,
          ),
        );
        addTearDown(restarted.dispose);
        expect(restarted.resumePositionFor('/m/old.mp3'), 61000);
        report.pass(id);
      },
    );
  }

  legacyFileMigrationChecks('A11', <String, Object>{});
  legacyFileMigrationChecks('A12', <String, Object>{
    'settings_schema_version': 0,
  });
  legacyFileMigrationChecks('A13', <String, Object>{
    'settings_schema_version': 1,
  });

  test(
    'A14 failed schema write does not migrate the resume file early',
    () async {
      final legacy = jsonEncode({'/m/old.mp3': 61000});
      final store = _MigrationFaultStore({
        'settings_schema_version': 1,
        'resume_positions_v1': legacy,
      })..fault = _MigrationFault.falseResult;
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final resumePath = p.join(_dir.path, 'resume_positions.json');
      final fileStore = FileResumePositionStore(
        resumePath,
        lockDirectory: _lockDir.path,
      );
      final settings = SettingsService(prefs, resumeStore: fileStore);
      addTearDown(settings.dispose);

      expect(settings.resumePositionFor('/m/old.mp3'), 61000);
      await settings.flushPendingWrites();
      expect(settings.schemaMigrationError, isNotNull);
      expect(
        FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ).load(),
        isEmpty,
        reason: 'the file store must not be migrated before v2 is durable',
      );
      final failed = await store.getAll();
      expect(failed['flutter.resume_positions_v1'], legacy);
      expect(failed.containsKey('flutter.resume_positions_v2'), isFalse);

      store.fault = _MigrationFault.none;
      await settings.flushPendingWrites();
      expect(settings.schemaMigrationError, isNull);
      final migrated = FileResumePositionStore(
        resumePath,
        lockDirectory: _lockDir.path,
      ).load();
      expect(migrated['/m/old.mp3']?.positionMs, 61000);
      expect(prefs.containsKey('resume_positions_v1'), isFalse);
      expect(
        prefs.containsKey('resume_positions_v2'),
        isFalse,
        reason: 'a retry must not leave a resurrectable legacy v2 key',
      );
      expect(
        prefs.getInt('settings_schema_version'),
        SettingsService.currentSchemaVersion,
      );

      final restarted = SettingsService(
        prefs,
        resumeStore: FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ),
      );
      addTearDown(restarted.dispose);
      expect(restarted.resumePositionFor('/m/old.mp3'), 61000);
      report.pass('A14');
    },
    timeout: _workerTimeout,
  );

  test('A15 failed reset clear keeps schema scratch recoverable', () async {
    final legacy = jsonEncode({'/m/old.mp3': 45000});
    final store =
        _MigrationFaultStore({
            'settings_schema_version': 1,
            'resume_positions_v1': legacy,
          })
          ..fault = _MigrationFault.falseResult
          ..failClear = true;
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    addTearDown(settings.dispose);

    await expectLater(settings.resetAll(), throwsA(isA<StateError>()));
    expect(settings.schemaMigrationPending, isTrue);
    expect(settings.schemaMigrationError, isNotNull);

    store.fault = _MigrationFault.none;
    await settings.flushPendingWrites();
    expect(settings.schemaMigrationPending, isFalse);
    expect(settings.schemaMigrationError, isNull);
    final all = await store.getAll();
    expect(all.containsKey('flutter.resume_positions_v1'), isFalse);
    expect(
      all['flutter.settings_schema_version'],
      SettingsService.currentSchemaVersion,
    );
    final upgraded = _decodeObject(all['flutter.resume_positions_v2']);
    expect((upgraded['/m/old.mp3'] as Map)['p'], 45000);
    report.pass('A15');
  }, timeout: _workerTimeout);

  test(
    'A16 reset joins a failing deferred write without requeueing it',
    () async {
      final store = _GatedResetStore({
        'settings_schema_version': SettingsService.currentSchemaVersion,
      });
      final settings = await _settingsOn(store);

      settings.volume = 17;
      final flush = settings.flushPendingWrites();
      await store.volumeWriteStarted.future;
      var resetDone = false;
      Object? resetError;
      final reset = settings.resetAll().then(
        (_) {
          resetDone = true;
        },
        onError: (Object error) {
          resetDone = true;
          resetError = error;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        resetDone,
        isFalse,
        reason: 'reset must join the in-flight deferred write',
      );

      store.volumeWriteGate.complete();
      await flush;
      await reset;
      expect(resetError, isA<StateError>());
      expect(settings.hasPendingSettingsWrites, isFalse);
      expect(settings.settingsPersistenceError, isNull);

      await settings.flushPendingWrites();
      final all = await store.getAll();
      expect(all.containsKey('flutter.playback_volume'), isFalse);
      expect(store.volumeWrites, hasLength(1));
      report.pass('A16');
    },
    timeout: _workerTimeout,
  );

  void useMacRecentsLock() {
    final dir = Directory(p.join(_dir.path, 'mac-recents'))..createSync();
    InstanceModeService.setFlagDirForTesting(dir.path);
    SettingsService.macRecentFilesLockForTesting = true;
    addTearDown(() {
      SettingsService.macRecentFilesLockForTesting = false;
      InstanceModeService.setFlagDirForTesting(null);
    });
  }

  test(
    'A17 macOS reload-and-lock add does not resurrect an external clear',
    () async {
      useMacRecentsLock();
      final store = InMemorySharedPreferencesStore.withData(
        _prefixed({
          'settings_schema_version': SettingsService.currentSchemaVersion,
          'recent_files': jsonEncode(['/m/a.mp4', '/m/b.mp4']),
        }),
      );
      final settings = await _settingsOn(store);
      expect(settings.recentFiles, ['/m/a.mp4', '/m/b.mp4']);

      await store.remove('flutter.recent_files');
      settings.addRecentFile('/m/new.mp4');
      await settings.flushPendingWrites();

      final all = await store.getAll();
      expect(all['flutter.recent_files'], jsonEncode(['/m/new.mp4']));
      expect(settings.recentFiles, ['/m/new.mp4']);
      expect(
        File(
          p.join(
            p.dirname(InstanceModeService.flagFilePath()),
            'recent_files.lock',
          ),
        ).existsSync(),
        isTrue,
        reason: 'the macOS recents sidecar must live in the flag directory',
      );
      report.pass('A17');
    },
    timeout: _workerTimeout,
  );

  test(
    'A18 macOS reload-and-lock clear prunes external recents/bookmarks',
    () async {
      useMacRecentsLock();
      final store = InMemorySharedPreferencesStore.withData(
        _prefixed({
          'settings_schema_version': SettingsService.currentSchemaVersion,
        }),
      );
      final settings = await _settingsOn(store);
      expect(settings.recentFiles, isEmpty);

      await store.setValue(
        'String',
        'flutter.recent_files',
        jsonEncode(['/m/other.mp4']),
      );
      await store.setValue(
        'String',
        'flutter.file_bookmarks_v1',
        jsonEncode({'/m/other.mp4': 'other-bookmark'}),
      );
      settings.clearRecentFiles();
      await settings.flushPendingWrites();

      final all = await store.getAll();
      expect(all.containsKey('flutter.recent_files'), isFalse);
      expect(all.containsKey('flutter.file_bookmarks_v1'), isFalse);
      expect(settings.recentFiles, isEmpty);
      report.pass('A18');
    },
    timeout: _workerTimeout,
  );

  test(
    'A19 macOS prune applies missing files to the latest reloaded list',
    () async {
      useMacRecentsLock();
      final existing = File(p.join(_dir.path, 'existing.mp3'))
        ..writeAsStringSync('x');
      final missing = p.join(_dir.path, 'missing.mp3');
      final store = InMemorySharedPreferencesStore.withData(
        _prefixed({
          'settings_schema_version': SettingsService.currentSchemaVersion,
          'recent_files': jsonEncode([missing]),
        }),
      );
      final settings = await _settingsOn(store);
      expect(settings.recentFiles, [missing]);

      await store.setValue(
        'String',
        'flutter.recent_files',
        jsonEncode([missing, existing.path]),
      );
      final changed = await settings.pruneRecentFiles(notifyListeners: false);
      expect(changed, isTrue);
      final all = await store.getAll();
      expect(all['flutter.recent_files'], jsonEncode([existing.path]));
      expect(settings.recentFiles, [existing.path]);
      report.pass('A19');
    },
    timeout: _workerTimeout,
  );

  test(
    'A20 merging prune keeps result.value bookmarks when reload fails',
    () async {
      final keep = File(p.join(_dir.path, 'keep.mp4'))..writeAsStringSync('x');
      final missing = p.join(_dir.path, 'missing.mp4');
      await _seedPrefs({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'recent_files': jsonEncode([keep.path, missing]),
        'file_bookmarks_v1': jsonEncode({
          keep.path: 'keep-bookmark',
          missing: 'missing-bookmark',
        }),
      });
      final store = _ReloadFailingMergingStore(
        storeFile: () async => _file,
        lockDirectory: _lockDir.path,
      );
      final settings = await _settingsOn(store);
      store.failReload = true;

      final changed = await settings.pruneRecentFiles(notifyListeners: false);
      expect(changed, isTrue);
      expect(settings.recentFiles, [keep.path]);
      expect(settings.fileBookmark(keep.path), 'keep-bookmark');
      expect(settings.fileBookmark(missing), isNull);
      final all = await _store().getAll();
      expect(
        all['flutter.recent_files'],
        jsonEncode([keep.path]),
        reason: 'the committed prune result must survive a failed reload',
      );
      report.pass('A20');
    },
    timeout: _workerTimeout,
  );

  test(
    'A21 reset invalidates caches rebuilt while reset was awaiting',
    () async {
      final resumePath = p.join(_dir.path, 'resume_positions.json');
      final gated = _GatedClearResumeStore(
        FileResumePositionStore(resumePath, lockDirectory: _lockDir.path),
      );
      SharedPreferences.setMockInitialValues({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'recent_files': jsonEncode(['/m/old.mp4']),
        'eq_bands': jsonEncode(List<double>.filled(10, 6)),
        'keybinds_v1': jsonEncode({
          'openFile': ['Ctrl+O'],
        }),
      });
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsService(prefs, resumeStore: gated);
      addTearDown(settings.dispose);

      final reset = settings.resetAll();
      await gated.clearStarted.future;
      // A late listener/rebuild reads these while reset is still awaiting.
      expect(settings.recentFiles, ['/m/old.mp4']);
      expect(settings.eqBands, everyElement(6.0));
      expect(settings.keybinds.keys, ['openFile']);

      gated.clearGate.complete();
      await reset;
      expect(settings.recentFiles, isEmpty);
      expect(settings.eqBands, everyElement(0.0));
      expect(settings.keybinds, isEmpty);
      report.pass('A21');
    },
    timeout: _workerTimeout,
  );

  test('A22 macOS prune is joined by reset before prefs clear', () async {
    useMacRecentsLock();
    final keep = File(p.join(_dir.path, 'keep.mp4'))..writeAsStringSync('x');
    final missing = p.join(_dir.path, 'missing.mp4');
    final store = _GatedRecentsWriteStore({
      'settings_schema_version': SettingsService.currentSchemaVersion,
      'recent_files': jsonEncode([keep.path, missing]),
    });
    final settings = await _settingsOn(store);
    store.gateRecents = true;

    final prune = settings.pruneRecentFiles(notifyListeners: false);
    await store.recentsWriteStarted.future;
    var resetDone = false;
    Object? resetError;
    final reset = settings.resetAll().then(
      (_) => resetDone = true,
      onError: (Object error) {
        resetDone = true;
        resetError = error;
      },
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      resetDone,
      isFalse,
      reason: 'reset must await a prune already in the recents lane',
    );

    store.recentsWriteGate.complete();
    expect(await prune, isTrue);
    await reset;
    expect(resetError, isNull);
    final all = await store.getAll();
    expect(all.containsKey('flutter.recent_files'), isFalse);
    expect(settings.recentFiles, isEmpty);
    report.pass('A22');
  }, timeout: _workerTimeout);

  test('A23 merging prune is joined by reset before prefs clear', () async {
    final keep = File(p.join(_dir.path, 'keep.mp4'))..writeAsStringSync('x');
    final missing = p.join(_dir.path, 'missing.mp4');
    await _seedPrefs({
      'settings_schema_version': SettingsService.currentSchemaVersion,
      'recent_files': jsonEncode([keep.path, missing]),
    });
    final store = _GatedMergingStore(
      storeFile: () async => _file,
      lockDirectory: _lockDir.path,
    );
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(
      prefs,
      resumeStore: FileResumePositionStore(
        p.join(_dir.path, 'resume_positions.json'),
        lockDirectory: _lockDir.path,
      ),
    );
    addTearDown(settings.dispose);
    store.gateUpdate = true;

    final prune = settings.pruneRecentFiles(notifyListeners: false);
    await store.updateStarted.future;
    var resetDone = false;
    final reset = settings.resetAll().then((_) => resetDone = true);
    await Future<void>.delayed(Duration.zero);
    expect(
      resetDone,
      isFalse,
      reason: 'reset must join the whole prune operation',
    );
    expect(
      store.clearCalledWhileUpdateBlocked,
      isFalse,
      reason: 'reset must not start prefs clear while prune is unsettled',
    );

    store.updateGate.complete();
    expect(await prune, isTrue);
    await reset;
    final all = await _store().getAll();
    expect(all.containsKey('flutter.recent_files'), isFalse);
    report.pass('A23');
  }, timeout: _workerTimeout);

  test(
    'A24 completed remove/save while schema gate held wins migration',
    () async {
      final legacy = jsonEncode({'/m/old.mp3': 61000, '/m/removed.mp3': 42000});
      final store = _MigrationFaultStore({
        'settings_schema_version': 1,
        'resume_positions_v1': legacy,
      })..gateNextDestination();
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final resumePath = p.join(_dir.path, 'resume_positions.json');
      final settings = SettingsService(
        prefs,
        resumeStore: FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ),
      );
      addTearDown(settings.dispose);
      await store.destinationStarted!.future;

      settings.saveResumePosition('/m/old.mp3', 99000);
      settings.saveResumePosition('/m/removed.mp3', null);
      await settings.flushResumePositions();
      store.destinationGate!.complete();
      await settings.flushPendingWrites();

      final fileStore = FileResumePositionStore(
        resumePath,
        lockDirectory: _lockDir.path,
      );
      expect(fileStore.load()['/m/old.mp3']?.positionMs, 99000);
      expect(fileStore.load().containsKey('/m/removed.mp3'), isFalse);
      expect(prefs.containsKey('resume_positions_v1'), isFalse);
      expect(prefs.containsKey('resume_positions_v2'), isFalse);

      final restarted = SettingsService(prefs, resumeStore: fileStore);
      addTearDown(restarted.dispose);
      expect(restarted.resumePositionFor('/m/old.mp3'), 99000);
      expect(restarted.resumePositionFor('/m/removed.mp3'), isNull);
      report.pass('A24');
    },
    timeout: _workerTimeout,
  );

  test(
    'A25 completed clear while schema gate held survives late v2 and restart',
    () async {
      final legacy = jsonEncode({'/m/old.mp3': 61000});
      final store = _MigrationFaultStore({
        'settings_schema_version': 1,
        'resume_positions_v1': legacy,
      })..gateNextDestination();
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final resumePath = p.join(_dir.path, 'resume_positions.json');
      final fileStore = FileResumePositionStore(
        resumePath,
        lockDirectory: _lockDir.path,
      );
      final settings = SettingsService(prefs, resumeStore: fileStore);
      addTearDown(settings.dispose);
      await store.destinationStarted!.future;

      settings.clearAllResumePositions();
      await settings.flushResumePositions();
      settings.saveResumePosition('/m/new.mp3', 77000);
      await settings.flushResumePositions();
      store.destinationGate!.complete();
      await settings.flushPendingWrites();

      final migrated = FileResumePositionStore(
        resumePath,
        lockDirectory: _lockDir.path,
      ).load();
      expect(migrated['/m/new.mp3']?.positionMs, 77000);
      expect(migrated.containsKey('/m/old.mp3'), isFalse);
      expect(
        settings.resumePositionFor('/m/new.mp3'),
        77000,
        reason: 'the handoff cache must retain completed post-clear saves',
      );
      expect(settings.resumePositionFor('/m/old.mp3'), isNull);
      expect(prefs.containsKey('resume_positions_v1'), isFalse);
      expect(
        (await store.getAll()).containsKey('flutter.resume_positions_v2'),
        isFalse,
        reason: 'a v2 key created after the clear must still be deleted',
      );

      final restarted = SettingsService(
        prefs,
        resumeStore: FileResumePositionStore(
          resumePath,
          lockDirectory: _lockDir.path,
        ),
      );
      addTearDown(restarted.dispose);
      expect(restarted.resumePositionFor('/m/new.mp3'), 77000);
      expect(restarted.resumePositionFor('/m/old.mp3'), isNull);
      report.pass('A25');
    },
    timeout: _workerTimeout,
  );

  test('A10 reset reports a false platform clear', () async {
    final store = _ClearFaultStore({
      'settings_schema_version': SettingsService.currentSchemaVersion,
      'playback_volume': 42.0,
    });
    final settings = await _settingsOn(store);

    await expectLater(
      settings.resetAll(),
      throwsA(isA<StateError>()),
      reason: 'a false platform clear must not be reported as success',
    );
    expect((await store.getAll())['flutter.playback_volume'], 42.0);

    store.failClear = false;
    await settings.resetAll();
    final all = await store.getAll();
    expect(all['flutter.playback_volume'], isNull);
    expect(
      all['flutter.settings_schema_version'],
      SettingsService.currentSchemaVersion,
    );
    report.pass('A10');
  });
}
