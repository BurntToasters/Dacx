import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:dacx/services/app_exit_hooks.dart';
import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/services/merging_preferences_store.dart';
import 'package:dacx/services/path_probe.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/temp_dir_cleanup.dart';

final report = Audit13Report(
  'recents-share',
  expectedIds: const ['M5.1', 'M5.2', 'M5.3', 'M5.4', 'M5.5', 'M5.6'],
);

/// Fails unless [work] ends well below the 2 s that an exit hook may take.
Future<void> _prompt(Future<void> work) =>
    work.timeout(const Duration(seconds: 1));

late Directory _dir;
late SharedPreferencesStorePlatform _store;
late Completer<void> _share;

/// Windows and Linux merge through a file; macOS uses a lock beside the prefs.
enum _Storage { merging, macLock }

String get _dead => p.join(_dir.path, 'share', 'dead.mp4');

Future<void> _useStorage(_Storage storage) async {
  final values = <String, Object>{
    'flutter.settings_schema_version': SettingsService.currentSchemaVersion,
    'flutter.recent_files': jsonEncode([_dead]),
  };
  switch (storage) {
    case _Storage.merging:
      _store = MergingPreferencesStore(
        storeFile: () async =>
            File(p.join(_dir.path, 'shared_preferences.json')),
        lockDirectory: _dir.path,
      );
      await _store.setValue(
        'Int',
        'flutter.settings_schema_version',
        SettingsService.currentSchemaVersion,
      );
      await _store.setValue(
        'String',
        'flutter.recent_files',
        jsonEncode([_dead]),
      );
    case _Storage.macLock:
      _store = InMemorySharedPreferencesStore.withData(values);
      SettingsService.macRecentFilesLockForTesting = true;
  }
  SharedPreferencesStorePlatform.instance = _store;
}

Future<SettingsService> _window() async {
  SharedPreferences.resetStatic();
  final settings = SettingsService(await SharedPreferences.getInstance());
  addTearDown(settings.dispose);
  return settings;
}

Future<List<Object?>> _savedRecents() async {
  final raw = (await _store.getAll())['flutter.recent_files'];
  return raw is String ? jsonDecode(raw) as List<Object?> : const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  late SharedPreferencesStorePlatform previous;

  setUp(() {
    _dir = Directory.systemTemp.createTempSync('dacx-audit13-share-');
    previous = SharedPreferencesStorePlatform.instance;
    InstanceModeService.setFlagDirForTesting(_dir.path);
    _share = Completer<void>();
    PathProbe.holdForTesting = _share.future;
  });
  tearDown(() async {
    if (!_share.isCompleted) _share.complete();
    PathProbe.holdForTesting = null;
    SettingsService.macRecentFilesLockForTesting = false;
    InstanceModeService.setFlagDirForTesting(null);
    SharedPreferencesStorePlatform.instance = previous;
    SharedPreferences.resetStatic();
    await deleteTempDir(_dir);
  });

  for (final storage in _Storage.values) {
    group(storage.name, () {
      test('M5.1 M5.2 exit does not wait and keeps a new file', () async {
        await _useStorage(storage);
        final settings = await _window();
        final prune = settings.pruneRecentFiles();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        settings.addRecentFile('/m/new.mp4');
        await _prompt(AppExitHooks.runAll());
        expect(await _savedRecents(), ['/m/new.mp4', _dead]);
        _share.complete();
        await prune;
        report
          ..pass('M5.1')
          ..pass('M5.2');
      });

      test('M5.3 reset does not wait and stays reset', () async {
        await _useStorage(storage);
        final settings = await _window();
        final prune = settings.pruneRecentFiles();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await _prompt(settings.resetAll());
        _share.complete();
        await prune;
        await settings.flushPendingWrites();
        expect(await _savedRecents(), isEmpty);
        expect(settings.recentFiles, isEmpty);
        report.pass('M5.3');
      });

      test('M5.4 a file opened during the check stays', () async {
        await _useStorage(storage);
        final settings = await _window();
        final prune = settings.pruneRecentFiles();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        settings.addRecentFile(_dead);
        _share.complete();
        await prune;
        await settings.flushPendingWrites();
        expect(await _savedRecents(), [_dead]);
        report.pass('M5.4');
      });

      test('M5.5 another window can save during the check', () async {
        await _useStorage(storage);
        final a = await _window();
        final b = await _window();
        final prune = a.pruneRecentFiles();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        b.addRecentFile('/m/b.mp4');
        await _prompt(b.flushPendingWrites());
        expect(await _savedRecents(), contains('/m/b.mp4'));
        _share.complete();
        await prune;
        report.pass('M5.5');
      });

      test('M5.6 missing files go once the check answers', () async {
        await _useStorage(storage);
        final kept = File(p.join(_dir.path, 'kept.mp4'))
          ..writeAsStringSync('x');
        final settings = await _window();
        settings.addRecentFile(kept.path);
        await settings.flushPendingWrites();
        final prune = settings.pruneRecentFiles();
        _share.complete();
        expect(await prune, isTrue);
        expect(await _savedRecents(), [kept.path]);
        expect(settings.recentFiles, [kept.path]);
        report.pass('M5.6');
      });
    });
  }
}
