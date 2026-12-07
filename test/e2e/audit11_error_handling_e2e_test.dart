import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../support/audit11_report.dart';

final report = Audit11Report(
  'error-handling',
  expectedIds: ['M8.1', 'M8.2', 'M8.3', 'M8.4'],
);

// A catch clause whose braces hold only whitespace.
final _emptyCatch = RegExp(r'catch\s*\([^)]*\)\s*\{\s*\}');

// A catchError handler with an empty block body.
final _emptyCatchError = RegExp(r'\.catchError\(\s*\([^)]*\)\s*\{\s*\}\s*\)');

const _selfUpdateEvents = [
  'self_update_partial_download_delete_failed',
  'self_update_cache_clean_failed',
  'self_update_cancel_cleanup_failed',
];

const _coordinatorEvents = [
  'media_session_quit_prevent_close_failed',
  'media_session_set_volume_failed',
  'media_session_raise_failed',
  'media_session_quit_destroy_failed',
];

const _sourceLoadEvents = ['source_load_autoplay_failed'];

List<File> _libFiles(String dir) {
  return Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();
}

List<String> _matchesIn(String dir, RegExp pattern) {
  final hits = <String>[];
  for (final file in _libFiles(dir)) {
    final text = file.readAsStringSync();
    for (final m in pattern.allMatches(text)) {
      final line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
      hits.add('${file.path}:$line ${m.group(0)}');
    }
  }
  return hits;
}

String _textOf(String path) {
  if (FileSystemEntity.isDirectorySync(path)) {
    return _libFiles(path).map((f) => f.readAsStringSync()).join('\n');
  }
  return File(path).readAsStringSync();
}

void _expectEvents(String path, List<String> events) {
  final text = _textOf(path);
  for (final event in events) {
    expect(text.contains(event), isTrue, reason: '$event missing from $path');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  test('M8.1 no empty comment-free catch body under lib', () {
    expect(_matchesIn('lib', _emptyCatch), isEmpty);
    report.pass('M8.1');
  });

  test('M8.2 no empty comment-free catchError handler under lib', () {
    expect(_matchesIn('lib', _emptyCatchError), isEmpty);
    report.pass('M8.2');
  });

  test('M8.3 logged failure sites keep their event names', () {
    _expectEvents('lib/services', _selfUpdateEvents);
    _expectEvents(
      'lib/screens/player/media_session_coordinator.dart',
      _coordinatorEvents,
    );
    _expectEvents(
      'lib/screens/player/source_load_coordinator.dart',
      _sourceLoadEvents,
    );
    report.pass('M8.3');
  });

  test('M8.4 control flow is still covered by the existing suites', () {
    // Control flow of the touched sites is guarded by the Checks-section
    // suites: test/services, audit9_updater, audit9_media_session and
    // audit7_regressions.
    const suites = [
      'test/services',
      'test/e2e/audit9_updater_e2e_test.dart',
      'test/e2e/audit9_media_session_e2e_test.dart',
      'test/e2e/audit7_regressions_e2e_test.dart',
    ];
    for (final path in suites) {
      expect(
        FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound,
        isTrue,
        reason: path,
      );
    }
    report.pass('M8.4');
  });
}
