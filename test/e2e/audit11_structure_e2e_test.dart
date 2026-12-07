import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../support/audit11_report.dart';

final report = Audit11Report(
  'structure',
  expectedIds: ['M10.1', 'M10.2', 'M10.3'],
);

const _maxLargeFileLines = 1000;
const _maxDartFileLines = 1100;

const _largeFiles = [
  'lib/main.dart',
  'lib/screens/player_screen.dart',
  'lib/screens/settings_screen.dart',
  'lib/services/settings_service.dart',
  'lib/services/self_update_service.dart',
];

const _bareNumberLibraries = [
  'lib/main.dart',
  'lib/services/settings_service.dart',
];

const _playerLibrary = 'lib/screens/player_screen.dart';

final _partDirective = RegExp(r"^part\s+'([^']+)';", multiLine: true);

// Same literal check as audit 9 M44.4.
final _bareMinimumSize = RegExp(r'\b(480|320|240|135)\b');

// Same picker check as audit 9 M15.6.
final _uncheckedLastOpen = RegExp(
  r'initialDirectory:\s*_settings\.lastOpenDirectory',
);

int _lineCount(String path) => File(path).readAsLinesSync().length;

/// The library file followed by every file named in its `part` directives.
List<String> _guardedFiles(String libraryPath) {
  final source = File(libraryPath).readAsStringSync();
  final dir = File(libraryPath).parent.path;
  final parts = [
    for (final match in _partDirective.allMatches(source))
      '$dir/${match.group(1)}',
  ];
  for (final part in parts) {
    expect(File(part).existsSync(), isTrue, reason: 'Missing part file $part');
  }
  return [libraryPath, ...parts];
}

void main() {
  tearDownAll(report.write);

  test('M10.1 the five large files stay at or under 1000 lines', () {
    final counts = {for (final path in _largeFiles) path: _lineCount(path)};
    final offenders = [
      for (final entry in counts.entries)
        if (entry.value > _maxLargeFileLines)
          '${entry.key} (${entry.value} lines)',
    ];
    expect(
      offenders,
      isEmpty,
      reason: counts.entries
          .map((e) => '${e.key}: ${e.value} lines')
          .join('\n'),
    );
    report.pass('M10.1');
  });

  test('M10.2 no lib Dart file outside l10n is over 1100 lines', () {
    final paths = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.path.replaceAll(r'\', '/'))
        .where(
          (path) => path.endsWith('.dart') && !path.startsWith('lib/l10n/'),
        )
        .toList();
    paths.sort();
    final offenders = <String>[];
    for (final path in paths) {
      final lines = _lineCount(path);
      if (lines > _maxDartFileLines) offenders.add('$path ($lines lines)');
    }
    expect(
      offenders,
      isEmpty,
      reason: 'Files over $_maxDartFileLines lines:\n${offenders.join('\n')}',
    );
    report.pass('M10.2');
  });

  test('M10.3 source guards still cover the part files of split libraries', () {
    for (final library in _bareNumberLibraries) {
      for (final path in _guardedFiles(library)) {
        expect(
          _bareMinimumSize.hasMatch(File(path).readAsStringSync()),
          isFalse,
          reason: 'Bare 480/320/240/135 literal in $path',
        );
      }
    }
    for (final path in _guardedFiles(_playerLibrary)) {
      final source = File(path).readAsStringSync();
      expect(
        source,
        isNot(contains('_mediaSurfaceTapTimer')),
        reason: '_mediaSurfaceTapTimer in $path',
      );
      expect(
        _uncheckedLastOpen.hasMatch(source),
        isFalse,
        reason: 'Unchecked lastOpenDirectory picker in $path',
      );
    }
    report.pass('M10.3');
  });
}
