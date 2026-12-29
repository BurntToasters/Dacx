import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_windows/shared_preferences_windows.dart';

import 'package:dacx/services/preferences_recovery.dart';

import '../support/audit13_report.dart';

final report = Audit13Report(
  'settings-file',
  expectedIds: const ['M14.1', 'M14.2', 'M14.3'],
);

class _TempPathProvider extends PathProviderWindows {
  _TempPathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

const _good = '{"flutter.last_open_directory":"/m/é","flutter.volume":80.0}';

List<int> _utf16(String text) => [
  0xFF,
  0xFE,
  for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
];

List<int> _cutInsideCharacter() {
  final bytes = utf8.encode(_good);
  return bytes.sublist(0, bytes.indexOf(0xC3) + 1);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  late Directory dir;
  late File file;
  late SharedPreferencesStorePlatform previousStore;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('dacx-settings-file-');
    file = File(p.join(dir.path, PreferencesRecovery.storeFileName));
    previousStore = SharedPreferencesStorePlatform.instance;
  });
  tearDown(() {
    SharedPreferencesStorePlatform.instance = previousStore;
    dir.deleteSync(recursive: true);
  });

  /// Starts with a fresh store, like a new process.
  Future<SharedPreferences> start({void Function(String)? onRecovered}) {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = SharedPreferencesWindows()
      ..pathProvider = _TempPathProvider(dir.path);
    return PreferencesRecovery.load(
      storeFile: () async => file,
      onRecovered: onRecovered,
    );
  }

  List<File> kept() => [
    for (final entry in dir.listSync().whereType<File>())
      if (p.basename(entry.path).contains('.corrupt-')) entry,
  ];

  test(
    'M14.1 M14.3 undecodable settings are set aside and Dacx starts',
    () async {
      final damaged = {
        'utf-16': _utf16(_good),
        'random bytes': [0x00, 0xFF, 0xC0, 0x80, 0xFE, 0x9F],
        'cut inside a character': _cutInsideCharacter(),
      };
      for (final MapEntry(key: kind, value: bytes) in damaged.entries) {
        file.writeAsBytesSync(bytes);
        String? movedTo;
        final prefs = await start(onRecovered: (path) => movedTo = path);
        expect(prefs.getKeys(), isEmpty, reason: kind);
        expect(movedTo, isNotNull, reason: kind);
        expect(File(movedTo!).readAsBytesSync(), bytes, reason: kind);
        expect(await prefs.setDouble('volume', 50), isTrue, reason: kind);
        final again = await start();
        expect(again.getDouble('volume'), 50, reason: kind);
        File(movedTo!).deleteSync();
      }
      report
        ..pass('M14.1')
        ..pass('M14.3');
    },
  );

  test('M14.2 a file that cannot be read is not treated as damaged', () async {
    file.writeAsStringSync(_good);
    final denied = FileSystemException(
      'Cannot open file',
      file.path,
      const OSError('Permission denied', 13),
    );
    Object? error;
    try {
      await PreferencesRecovery.load(
        loader: () async => throw denied,
        storeFile: () async => file,
      );
    } catch (e) {
      error = e;
    }
    expect(error, same(denied));
    expect(file.readAsStringSync(), _good);
    expect(kept(), isEmpty);
    report.pass('M14.2');
  });
}
