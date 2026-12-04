import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/services/settings_service.dart';

import '../support/audit10_report.dart';

const _schemaKey = 'settings_schema_version';

Future<SharedPreferences> _prefsWith(Map<String, Object> seed) async {
  SharedPreferences.setMockInitialValues(seed);
  SharedPreferences.resetStatic();
  return SharedPreferences.getInstance();
}

/// Reads the defaults a service exposes, for comparing a reset service with a
/// fresh one.
Map<String, Object?> _snapshot(SettingsService s) => <String, Object?>{
  'volume': s.volume,
  'eqBands': s.eqBands,
  'themeMode': s.themeMode,
  'windowOpacity': s.windowOpacity,
  'windowBlurEnabled': s.windowBlurEnabled,
  'updateCheckEnabled': s.updateCheckEnabled,
  'recentFiles': s.recentFiles,
  'keybinds': s.keybinds,
  'lastOpenDirectory': s.lastOpenDirectory,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit10Report(
    'settings',
    expectedIds: ['M10.1', 'M10.2', 'M10.3', 'M12.1', 'M12.2', 'M12.3'],
  );
  tearDownAll(report.write);

  group('finding 10: resetAll', () {
    test('M10.1 reset restamps the current schema version', () async {
      final prefs = await _prefsWith({'playback_volume': 40.0});
      final settings = SettingsService(prefs);
      await settings.resetAll();

      expect(prefs.getInt(_schemaKey), SettingsService.currentSchemaVersion);
      expect(settings.schemaVersion, SettingsService.currentSchemaVersion);

      // The next launch must not re-run migrations on the reset data.
      final legacy = jsonEncode({'/m/a.mp3': 5000});
      await prefs.setString('resume_positions_v1', legacy);
      SettingsService(prefs);
      expect(prefs.getString('resume_positions_v1'), legacy);
      report.pass('M10.1');
    });

    test('M10.2 a new service after reset sees every default', () async {
      final fresh = await _prefsWith({});
      final defaults = _snapshot(SettingsService(fresh));

      final prefs = await _prefsWith({
        'playback_volume': 40.0,
        'appearance_theme': 'light',
        'window_opacity': 0.7,
        'update_check_enabled': false,
        'recent_files': jsonEncode(['/m/a.mp3']),
      });
      final settings = SettingsService(prefs);
      settings.keybinds = {
        'openFile': ['Ctrl+Shift+K'],
      };
      await settings.resetAll();

      final after = SettingsService(prefs);
      expect(_snapshot(after), equals(defaults));
      report.pass('M10.2');
    });

    test('M10.3 no other key survives the reset', () async {
      final prefs = await _prefsWith({
        'playback_volume': 40.0,
        'recent_files': jsonEncode(['/m/a.mp3']),
        'appearance_theme': 'light',
        'eq_bands': jsonEncode(List<double>.filled(10, 3)),
        'custom_unknown_key': 'stale',
      });
      final settings = SettingsService(prefs);
      await settings.resetAll();

      expect(prefs.getKeys(), equals({_schemaKey}));
      report.pass('M10.3');
    });
  });

  group('finding 12: recents cache', () {
    test('M12.1 two reads with no write return the same list', () async {
      final prefs = await _prefsWith({
        'recent_files': jsonEncode(['/m/a.mp3', '/m/b.mp3']),
      });
      final settings = SettingsService(prefs);

      final first = settings.recentFiles;
      final second = settings.recentFiles;
      expect(identical(first, second), isTrue);
      expect(second, ['/m/a.mp3', '/m/b.mp3']);
      report.pass('M12.1');
    });

    test(
      'M12.2 cache follows add, remove, clear and reset and is read only',
      () async {
        final dir = Directory.systemTemp.createTempSync('dacx-a10-recents-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final existing = File('${dir.path}/kept.mp3')..writeAsStringSync('x');
        final missing = '${dir.path}/gone.mp3';

        final prefs = await _prefsWith({
          'recent_files': jsonEncode([existing.path, missing]),
        });
        final settings = SettingsService(prefs);

        final before = settings.recentFiles;
        expect(() => before.add('/m/x.mp3'), throwsUnsupportedError);
        expect(settings.recentFiles, [existing.path, missing]);

        settings.addRecentFile('/m/new.mp3');
        expect(settings.recentFiles.first, '/m/new.mp3');

        settings.clearRecentFiles();
        expect(settings.recentFiles, isEmpty);

        settings.addRecentFile('/m/again.mp3');
        expect(settings.recentFiles, ['/m/again.mp3']);
        await settings.pruneRecentFiles();
        expect(settings.recentFiles, isEmpty);

        settings.addRecentFile('/m/last.mp3');
        expect(settings.recentFiles, ['/m/last.mp3']);
        await settings.resetAll();
        expect(settings.recentFiles, isEmpty);
        report.pass('M12.2');
      },
    );

    test('M12.3 order, de-duplication and the size limit hold', () async {
      final prefs = await _prefsWith({});
      final settings = SettingsService(prefs);
      for (var i = 0; i < 25; i++) {
        settings.addRecentFile('/m/f$i.mp3');
      }
      expect(settings.recentFiles.length, SettingsService.maxRecentFiles);
      expect(settings.recentFiles.first, '/m/f24.mp3');
      expect(settings.recentFiles.last, '/m/f5.mp3');

      settings.addRecentFile('/m/f10.mp3');
      final files = settings.recentFiles;
      expect(files.length, SettingsService.maxRecentFiles);
      expect(files.first, '/m/f10.mp3');
      expect(files[1], '/m/f24.mp3');
      expect(files.where((f) => f == '/m/f10.mp3').length, 1);
      expect(files.contains('/m/f4.mp3'), isFalse);
      report.pass('M12.3');
    });
  });
}
