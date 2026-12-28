import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/services/windows_shell_service.dart';

import '../test/support/audit13_report.dart';

/// Real Jump List check for Windows. Run with:
///
///   fvm flutter test integration_test/windows_jump_list_e2e_test.dart -d windows
///
/// Failure modes: `test/e2e/audit13_jump_list.failures.md`.
final report = Audit13Report(
  'jump-list',
  expectedIds: const ['M20.1', 'M20.2', 'M20.3', 'M20.4'],
);

/// Format id of `System.Title`, as Windows stores it in a shell link.
const _titleFormatId = [
  0xE0, 0x85, 0x9F, 0xF2, 0xF9, 0x4F, 0x68, 0x10, //
  0xAB, 0x91, 0x08, 0x00, 0x2B, 0x27, 0xB3, 0xD9,
];

List<int> _utf16(String text) => [
  for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
];

bool _contains(List<int> bytes, List<int> part) {
  for (var i = 0; i + part.length <= bytes.length; i++) {
    var j = 0;
    while (j < part.length && bytes[i + j] == part[j]) {
      j++;
    }
    if (j == part.length) return true;
  }
  return false;
}

/// Jump List files that mention [name].
List<File> _listsWith(String name) {
  final folder = Directory(
    p.join(
      Platform.environment['APPDATA']!,
      'Microsoft',
      'Windows',
      'Recent',
      'CustomDestinations',
    ),
  );
  if (!folder.existsSync()) return const [];
  return [
    for (final file in folder.listSync().whereType<File>())
      if (_contains(file.readAsBytesSync(), _utf16(name))) file,
  ];
}

Future<bool?> _update(List<String> paths) =>
    const MethodChannel(InstanceModeService.windowMethodChannelName)
        .invokeMethod<bool>(
          WindowsShellService.updateJumpListMethod,
          WindowsShellService.filterJumpListPaths(paths),
        );

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  testWidgets('the Jump List follows the recent files', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dacx-jump-list-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final run = DateTime.now().microsecondsSinceEpoch;
    String file(String name) {
      final path = p.join(dir.path, name);
      File(path).writeAsBytesSync([0]);
      return path;
    }

    final first = 'dacx-$run-größe-映画.mp4';
    expect(await _update([file(first)]), isTrue);
    final lists = _listsWith(first);
    expect(lists, hasLength(1));
    report.pass('M20.4');
    expect(_contains(lists.single.readAsBytesSync(), _titleFormatId), isTrue);
    report.pass('M20.2');

    expect(await _update(const []), isTrue);
    expect(_listsWith(first), isEmpty);
    report.pass('M20.1');

    final second = 'dacx-$run-second.mp4';
    expect(await _update([file(second)]), isTrue);
    expect(_listsWith(second), hasLength(1));
    expect(_listsWith(first), isEmpty);
    report.pass('M20.3');
    expect(await _update(const []), isTrue);
  }, skip: !Platform.isWindows);
}
