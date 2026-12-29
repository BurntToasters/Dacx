import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/services/resume_position_store.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/temp_dir_cleanup.dart';
import '../support/unreadable_file.dart';

/// Failure modes: `audit13_two_windows.failures.md`.
final report = Audit13Report(
  'two-windows',
  expectedIds: [for (var i = 1; i <= 6; i++) 'M29.$i'],
);

const _minute = 60000;

late Directory _dir;
late File _file;

Map<String, ResumeEntry> _onDisk() =>
    FileResumePositionStore(_file.path).load();

/// One Dacx window. All of them share the file with the saved positions.
Future<SettingsService> _window() async {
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

Future<void> _seed(int count) => FileResumePositionStore(_file.path).save({
  for (var i = 1; i <= count; i++)
    '/m/$i.mp4': ResumeEntry(positionMs: i * _minute, lastAccessMs: i),
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    _dir = Directory.systemTemp.createTempSync('dacx-two-windows-');
    _file = File(p.join(_dir.path, 'resume_positions.json'));
    addTearDown(() => deleteTempDir(_dir));
  });
  tearDownAll(report.write);

  test('M29.1 a file resumes where the other window left it', () async {
    final a = await _window();
    final b = await _window();
    a.saveResumePosition('/m/film.mp4', 10 * _minute);
    await a.flushPendingWrites();
    expect(b.resumePositionFor('/m/film.mp4'), 10 * _minute);
    b.saveResumePosition('/m/film.mp4', 40 * _minute);
    await b.flushPendingWrites();

    expect(a.resumePositionFor('/m/film.mp4'), 40 * _minute);
    await a.flushPendingWrites();
    expect(_onDisk()['/m/film.mp4']!.positionMs, 40 * _minute);
    report.pass('M29.1');
  });

  test('M29.2 M29.3 a full list keeps what the other window saved', () async {
    await _seed(100);
    final a = await _window();
    final b = await _window();
    expect(a.resumePositionFor('/m/100.mp4'), 100 * _minute);
    await a.flushPendingWrites();

    // For window A, this file is still the oldest one.
    b.saveResumePosition('/m/1.mp4', 50 * _minute);
    a.saveResumePosition('/m/new.mp4', 7 * _minute);
    await b.flushPendingWrites();
    await a.flushPendingWrites();

    final saved = _onDisk();
    expect(saved['/m/1.mp4']?.positionMs, 50 * _minute);
    expect(saved['/m/new.mp4']?.positionMs, 7 * _minute);
    report.pass('M29.2');
    expect(saved, hasLength(100));
    expect(saved.containsKey('/m/2.mp4'), isFalse);
    report.pass('M29.3');
  });

  test('M29.4 M29.5 changes that are not written yet stay', () async {
    await _seed(5);
    final a = await _window();
    a.saveResumePosition('/m/3.mp4', 33 * _minute);
    a.saveResumePosition('/m/new.mp4', 9 * _minute);
    a.saveResumePosition('/m/4.mp4', null);
    expect(a.resumePositionFor('/m/3.mp4'), 33 * _minute);
    expect(a.resumePositionFor('/m/new.mp4'), 9 * _minute);
    report.pass('M29.4');
    expect(a.resumePositionFor('/m/4.mp4'), isNull);

    // Also while the write is under way.
    final writing = a.flushPendingWrites();
    expect(a.resumePositionFor('/m/3.mp4'), 33 * _minute);
    expect(a.resumePositionFor('/m/new.mp4'), 9 * _minute);
    expect(a.resumePositionFor('/m/4.mp4'), isNull);
    await writing;
    await a.flushPendingWrites();
    expect(a.resumePositionFor('/m/4.mp4'), isNull);
    expect(_onDisk().keys, isNot(contains('/m/4.mp4')));
    expect(_onDisk()['/m/3.mp4']!.positionMs, 33 * _minute);
    report.pass('M29.5');
  });

  test('M29.6 a read error does not forget what is known', () async {
    await _seed(5);
    final a = await _window();
    expect(a.resumePositionFor('/m/3.mp4'), 3 * _minute);
    await a.flushPendingWrites();
    final restore = makeUnreadable(_file);
    final known = a.resumePositionFor('/m/3.mp4');
    restore();
    expect(known, 3 * _minute);
    report.pass('M29.6');
  });
}
