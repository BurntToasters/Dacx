import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/services/resume_position_store.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/temp_dir_cleanup.dart';

final report = Audit13Report(
  'saved-positions',
  expectedIds: const ['M4.1', 'M4.2', 'M4.3', 'M4.4', 'M4.5', 'M4.6', 'M4.7'],
);

const _minute = 60000;

late Directory _dir;
late File _file;

Map<String, ResumeEntry> _onDisk() =>
    FileResumePositionStore(_file.path).load();

Future<void> _seedHistory() => FileResumePositionStore(_file.path).save({
  for (var i = 1; i <= 50; i++)
    '/m/$i.mp4': ResumeEntry(positionMs: i * _minute, lastAccessMs: i),
});

/// Makes every read of the file fail until the returned callback runs.
void Function() _makeUnreadable() {
  if (Platform.isWindows) {
    // Another program's lock makes reads fail with a sharing violation.
    final other = _file.openSync(mode: FileMode.append)
      ..lockSync(FileLock.exclusive);
    return () {
      other.unlockSync();
      other.closeSync();
    };
  }
  void chmod(String mode) =>
      expect(Process.runSync('chmod', [mode, _file.path]).exitCode, 0);
  chmod('000');
  return () => chmod('644');
}

Future<SettingsService> _settings() async {
  SharedPreferences.setMockInitialValues({
    'settings_schema_version': SettingsService.currentSchemaVersion,
    'resume_playback_enabled': true,
  });
  final settings = SettingsService(
    await SharedPreferences.getInstance(),
    resumeStore: FileResumePositionStore(_file.path),
  );
  addTearDown(settings.dispose);
  return settings;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  setUp(() {
    _dir = Directory.systemTemp.createTempSync('dacx-audit13-positions-');
    _file = File(p.join(_dir.path, 'resume_positions.json'));
  });
  tearDown(() => deleteTempDir(_dir));

  test('M4.1 M4.3 a failed read keeps the history and the new entry', () async {
    await _seedHistory();
    final settings = await _settings();
    final restore = _makeUnreadable();
    settings.saveResumePosition('/m/new.mp4', 7 * _minute);
    await settings.flushPendingWrites();
    restore();
    expect(_onDisk().length, 50);
    expect(settings.resumePersistenceError, isNotNull);
    report.pass('M4.1');

    await settings.flushPendingWrites();
    final saved = _onDisk();
    expect(saved.length, 51);
    expect(saved['/m/new.mp4']?.positionMs, 7 * _minute);
    expect(saved['/m/30.mp4']?.positionMs, 30 * _minute);
    expect(settings.resumePersistenceError, isNull);
    report.pass('M4.3');
  });

  test(
    'M4.2 a failed read during an access update keeps the history',
    () async {
      await _seedHistory();
      final settings = await _settings();
      expect(settings.resumePositionFor('/m/3.mp4'), 3 * _minute);
      final restore = _makeUnreadable();
      await settings.flushPendingWrites();
      restore();
      expect(_onDisk().length, 50);
      await settings.flushPendingWrites();
      expect(_onDisk().length, 50);
      expect(_onDisk()['/m/3.mp4']!.lastAccessMs, greaterThan(3));
      report.pass('M4.2');
    },
  );

  test('M4.4 a damaged file does not block later saves', () async {
    for (final damaged in [
      '{"entries":{"/m/a.mp4":{"p":'.codeUnits,
      [0xff, 0xfe, 0x7b, 0x00, 0xc3, 0x28],
    ]) {
      _file.writeAsBytesSync(damaged);
      final settings = await _settings();
      settings.saveResumePosition('/m/new.mp4', _minute);
      await settings.flushPendingWrites();
      expect(settings.resumePersistenceError, isNull);
      expect(_onDisk().keys, ['/m/new.mp4']);
    }
    report.pass('M4.4');
  });

  test('M4.5 the first save creates the file', () async {
    final settings = await _settings();
    settings.saveResumePosition('/m/new.mp4', _minute);
    await settings.flushPendingWrites();
    expect(_onDisk().keys, ['/m/new.mp4']);
    report.pass('M4.5');
  });

  test('M4.6 positions come back once the file is readable', () async {
    await _seedHistory();
    final settings = await _settings();
    final restore = _makeUnreadable();
    expect(settings.resumePositionFor('/m/3.mp4'), isNull);
    restore();
    expect(settings.resumePositionFor('/m/3.mp4'), 3 * _minute);
    report.pass('M4.6');
  });

  test('M4.7 the exit flush ends while the file stays unreadable', () async {
    await _seedHistory();
    final settings = await _settings();
    final restore = _makeUnreadable();
    settings.saveResumePosition('/m/new.mp4', _minute);
    final clock = Stopwatch()..start();
    await settings.flushPendingWrites();
    clock.stop();
    restore();
    expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
    expect(_onDisk().length, 50);
    report.pass('M4.7');
  });
}
