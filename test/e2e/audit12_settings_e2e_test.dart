import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dacx/services/merging_preferences_store.dart';
import 'package:dacx/services/preferences_recovery.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../support/audit12_report.dart';
import '../support/temp_dir_cleanup.dart';

late Directory _dir;
late File _file;

MergingPreferencesStore _store() =>
    MergingPreferencesStore(storeFile: () async => _file);

Future<SettingsService> _settingsOn(
  SharedPreferencesStorePlatform store,
) async {
  SharedPreferencesStorePlatform.instance = store;
  SharedPreferences.resetStatic();
  final settings = SettingsService(await SharedPreferences.getInstance());
  addTearDown(settings.dispose);
  return settings;
}

Future<SettingsService> _mockSettings(Map<String, Object> values) async {
  SharedPreferences.setMockInitialValues(values);
  SharedPreferences.resetStatic();
  final settings = SettingsService(await SharedPreferences.getInstance());
  addTearDown(settings.dispose);
  return settings;
}

Map<String, Object?> _decodeFile() =>
    jsonDecode(_file.readAsStringSync()) as Map<String, Object?>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit12Report(
    'settings',
    expectedIds: [
      'M3.1',
      'M3.2',
      'M3.3',
      'M3.4',
      'M3.5',
      'M3.6',
      'M3.7',
      'M3.8',
      'M3.9',
      'M3.10',
    ],
  );
  tearDownAll(report.write);

  setUp(() {
    _dir = Directory.systemTemp.createTempSync('dacx-a12-settings-');
    _file = File(p.join(_dir.path, PreferencesRecovery.storeFileName));
    SharedPreferences.resetStatic();
  });

  tearDown(() async {
    SharedPreferencesStorePlatform.instance =
        InMemorySharedPreferencesStore.empty();
    SharedPreferences.resetStatic();
    await deleteTempDir(_dir);
  });

  group('finding 13: typed reads', () {
    test('M3.1 wrong-typed stored values read as defaults', () async {
      final settings = await _mockSettings({
        'playback_volume': 'x',
        'recent_files': ['/m/a.mp4'],
        'playback_auto_play': 1,
        'playback_speed': 'fast',
        'window_width': 'wide',
        'window_height': true,
        'subtitle_font_size': 'big',
        'eq_bands': 5,
        'keybinds_v1': 7,
        'resume_positions_v2': ['/m/a.mp4'],
      });
      expect(settings.volume, 100.0);
      expect(settings.recentFiles, isEmpty);
      expect(settings.autoPlay, isTrue);
      expect(settings.speed, 1.0);
      expect(settings.windowSize, isNull);
      expect(settings.subtitleFontSize, 38);
      expect(settings.eqBands, List<double>.filled(10, 0));
      expect(settings.keybinds, isEmpty);
      expect(settings.resumePositionFor('/m/a.mp4'), isNull);
      report.pass('M3.1');
    });

    test('M3.2 an int stored volume reads as a double', () async {
      final whole = await _mockSettings({'playback_volume': 100});
      expect(whole.volume, isA<double>());
      expect(whole.volume, 100.0);
      final partial = await _mockSettings({'playback_volume': 35});
      expect(partial.volume, isA<double>());
      expect(partial.volume, 35.0);
      report.pass('M3.2');
    });

    test('M3.3 no direct typed prefs getter remains in settings sources', () {
      final pattern = RegExp(
        r'prefs\.get(Bool|Int|Double|String|StringList)\(',
      );
      final sources = [
        File('lib/services/settings_service.dart'),
        ...Directory('lib/services/settings')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart')),
      ];
      final hits = <String>[];
      for (final file in sources) {
        for (final m in pattern.allMatches(file.readAsStringSync())) {
          hits.add('${file.path}: ${m.group(0)}');
        }
      }
      expect(hits, isEmpty);
      expect(
        File('lib/services/settings/safe_prefs.dart').existsSync(),
        isTrue,
      );
      report.pass('M3.3');
    });
  });

  group('finding 6: merging preferences store', () {
    test(
      'M3.4 a write by one store does not drop a key another wrote',
      () async {
        await _store().setValue('String', 'flutter.seed', 'x');
        final a = _store();
        final b = _store();
        final bWrite = b.setValue('String', 'flutter.from_b', 'b');
        await a.setValue('String', 'flutter.from_a', 'a');
        expect(await bWrite, isTrue);
        final all = await _store().getAll();
        expect(all['flutter.seed'], 'x');
        expect(all['flutter.from_a'], 'a');
        expect(all['flutter.from_b'], 'b');
        report.pass('M3.4');
      },
    );

    test('M3.5 refreshFromDisk shows recents another store wrote', () async {
      final b = await _settingsOn(_store());
      expect(b.recentFiles, isEmpty);
      await _store().setValue(
        'String',
        'flutter.recent_files',
        jsonEncode(['/m/a.mp4']),
      );
      await b.refreshFromDisk();
      expect(b.recentFiles, ['/m/a.mp4']);
      report.pass('M3.5');
    });

    test('M3.5 an unawaited write is visible to the next read', () async {
      final store = _store();
      final write = store.setValue('String', 'flutter.pending', 'v');
      final all = await store.getAll();
      expect(all['flutter.pending'], 'v');
      expect(await write, isTrue);

      SharedPreferencesStorePlatform.instance = _store();
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      unawaited(prefs.setString('recent_files', jsonEncode(['/m/b.mp4'])));
      await prefs.reload();
      expect(prefs.getString('recent_files'), jsonEncode(['/m/b.mp4']));
      report.pass('M3.5');
    });

    test('M3.6 a normal write leaves no temp file and the target stays whole', () async {
      await _store().setValue('String', 'flutter.a', 'one');
      expect(_dir.listSync().map((e) => p.basename(e.path)).toList()..sort(), [
        PreferencesRecovery.storeFileName,
        '${PreferencesRecovery.storeFileName}.lock',
      ]);
      expect(_decodeFile()['flutter.a'], 'one');
      // A partial temp file left by an earlier crash never shadows the target.
      File(p.join(_dir.path, '${PreferencesRecovery.storeFileName}.tmp'))
          .writeAsStringSync('{"flutter.a": "tr');
      expect((await _store().getAll())['flutter.a'], 'one');
      report.pass('M3.6');
    });

    test(
      'M3.7 undecodable file throws FormatException; empty file reads empty',
      () async {
        await _store().setValue('String', 'flutter.a', 'one');
        final reader = _store();
        await reader.getAll();
        _file.writeAsStringSync('{"flutter.a": ');
        await expectLater(reader.getAll(), throwsA(isA<FormatException>()));
        // A write over the corrupt file keeps the last map this store read.
        expect(await reader.setValue('String', 'flutter.b', 'two'), isTrue);
        final repaired = _decodeFile();
        expect(repaired['flutter.a'], 'one');
        expect(repaired['flutter.b'], 'two');
        _file.writeAsStringSync('');
        expect(await _store().getAll(), isEmpty);
        _file.deleteSync();
        expect(await _store().getAll(), isEmpty);
        report.pass('M3.7');
      },
    );

    test('M3.8 ten unawaited writes all land, in issue order', () async {
      final store = _store();
      final writes = <Future<bool>>[];
      for (var i = 0; i < 10; i++) {
        writes.add(store.setValue('Int', 'flutter.n$i', i));
        writes.add(store.setValue('Int', 'flutter.same', i));
      }
      final results = await Future.wait(writes);
      expect(results.every((ok) => ok), isTrue);
      final all = await _store().getAll();
      for (var i = 0; i < 10; i++) {
        expect(all['flutter.n$i'], i);
      }
      expect(all['flutter.same'], 9);
      report.pass('M3.8');
    });

    test('M3.9 a file written by the old plugin loads unchanged', () async {
      _file.writeAsStringSync(
        jsonEncode({
          'flutter.playback_volume': 42.0,
          'flutter.recent_files': jsonEncode(['/m/a.mp4']),
          'flutter.allow_multiple_instances': true,
          'flutter.playlist_names': ['a', 'b'],
        }),
      );
      final all = await _store().getAll();
      expect(all['flutter.playback_volume'], 42.0);
      expect(all['flutter.recent_files'], jsonEncode(['/m/a.mp4']));
      expect(all['flutter.allow_multiple_instances'], true);
      expect(all['flutter.playlist_names'], ['a', 'b']);

      final settings = await _settingsOn(_store());
      expect(settings.volume, 42.0);
      expect(settings.recentFiles, ['/m/a.mp4']);

      await _store().setValue('Double', 'flutter.playback_volume', 10.0);
      expect(_decodeFile()['flutter.playback_volume'], 10.0);
      expect(_dir.listSync().map((e) => p.basename(e.path)).toList()..sort(), [
        'shared_preferences.json',
        'shared_preferences.json.lock',
      ]);
      report.pass('M3.9');
    });

    test(
      'M3.10 volumeBeforeMute persists, clamps to 1 to 100, resetAll clears it',
      () async {
        final first = await _settingsOn(_store());
        expect(first.volumeBeforeMute, 100.0);
        first.volumeBeforeMute = 40;
        expect(first.volumeBeforeMute, 40.0);
        await first.flushPendingWrites();
        final reopened = await _settingsOn(_store());
        expect(reopened.volumeBeforeMute, 40.0);

        reopened.volumeBeforeMute = 0;
        expect(reopened.volumeBeforeMute, 1.0);
        reopened.volumeBeforeMute = 500;
        expect(reopened.volumeBeforeMute, 100.0);

        reopened.volumeBeforeMute = 40;
        await reopened.flushPendingWrites();
        await reopened.resetAll();
        expect(
          (await _store().getAll()).containsKey('flutter.volume_before_mute'),
          isFalse,
        );
        final afterReset = await _settingsOn(_store());
        expect(afterReset.volumeBeforeMute, 100.0);

        expect(
          (await _mockSettings({'volume_before_mute': 0.0})).volumeBeforeMute,
          1.0,
        );
        expect(
          (await _mockSettings({'volume_before_mute': 250.0})).volumeBeforeMute,
          100.0,
        );
        expect(
          (await _mockSettings({'volume_before_mute': 'x'})).volumeBeforeMute,
          100.0,
        );
        report.pass('M3.10');
      },
    );
  });
}
