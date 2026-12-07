import 'dart:io';

import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/error_log_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/audit12_report.dart';

final report = Audit12Report(
  'error-log',
  expectedIds: ['M4.1', 'M4.2', 'M4.3'],
);

List<String> _lines(String path) {
  final file = File(path);
  if (!file.existsSync()) return const [];
  return file
      .readAsStringSync()
      .split('\n')
      .where((line) => line.isNotEmpty)
      .toList();
}

void main() {
  late Directory tmp;
  late String path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('audit12_error_log_');
    path = '${tmp.path}/${ErrorLogStore.fileName}';
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  tearDownAll(report.write);

  test('M4.1 1200 identical errors keep the first error and one summary', () {
    final store = ErrorLogStore(path, maxBytes: 2048);
    final service = DebugLogService(isEnabled: () => true, errorStore: store);
    for (var i = 0; i < 1200; i++) {
      service.log(
        category: DebugLogCategory.error,
        event: 'decode_failed',
        message: 'same',
      );
    }
    service.dispose();

    final lines = _lines(path);
    expect(lines, hasLength(2));
    expect(lines.first, contains('decode_failed'));
    expect(lines.last, 'previous error repeated 1199 more times');
    expect(File(store.rotatedPath).existsSync(), isFalse);
    report.pass('M4.1');
  });

  test('M4.2 a different error writes the repeat summary before itself', () {
    final store = ErrorLogStore(path, maxBytes: 4096);
    final service = DebugLogService(isEnabled: () => true, errorStore: store);
    for (var i = 0; i < 5; i++) {
      service.log(
        category: DebugLogCategory.error,
        event: 'decode_failed',
        message: 'same',
      );
    }
    service.log(
      category: DebugLogCategory.error,
      event: 'open_failed',
      message: 'other',
    );

    final lines = _lines(path);
    expect(lines, hasLength(3));
    expect(lines[0], contains('decode_failed'));
    expect(lines[1], 'previous error repeated 4 more times');
    expect(lines[2], contains('open_failed'));
    report.pass('M4.2');
  });

  test(
    'M4.2 flushRepeats writes the summary once and a later repeat is written',
    () {
      final store = ErrorLogStore(path);
      store.append('A', dedupeKey: 'a');
      store.append('A', dedupeKey: 'a');
      store.append('A', dedupeKey: 'a');
      store.flushRepeats();
      store.flushRepeats();
      store.append('A', dedupeKey: 'a');
      store.append('C');
      expect(_lines(path), [
        'A',
        'previous error repeated 2 more times',
        'A',
        'C',
      ]);
      report.pass('M4.2');
    },
  );

  test(
    'M4.3 clearStoredErrors removes both files and keeps memory entries',
    () {
      File(path).writeAsStringSync('older session error\n');
      final store = ErrorLogStore(path, maxBytes: 512);
      expect(store.previousSessions, contains('older session error'));
      final service = DebugLogService(isEnabled: () => true, errorStore: store);
      for (var i = 0; i < 40; i++) {
        service.log(
          category: DebugLogCategory.error,
          event: 'event_$i',
          message: 'msg $i',
        );
      }
      expect(File(store.rotatedPath).existsSync(), isTrue);
      final entriesBefore = service.entryCount;
      var notified = false;
      service.addListener(() => notified = true);

      service.clearStoredErrors();

      expect(File(path).existsSync(), isFalse);
      expect(File(store.rotatedPath).existsSync(), isFalse);
      expect(store.previousSessions, isEmpty);
      expect(ErrorLogStore(path).previousSessions, isEmpty);
      expect(service.entryCount, entriesBefore);
      expect(notified, isTrue);
      report.pass('M4.3');
    },
  );
}
