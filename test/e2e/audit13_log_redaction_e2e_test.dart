import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/error_log_store.dart';

import '../support/audit13_report.dart';

/// Failure modes: `audit13_log_redaction.failures.md`.
final report = Audit13Report(
  'log-redaction',
  expectedIds: const [
    'M23.1',
    'M23.2',
    'M23.3',
    'M23.4',
    'M23.5',
    'M23.6',
    'M23.7',
    'M23.8',
    'M23.9',
  ],
);

/// Parts that must never appear in an exported log. Matched without case.
final _private = RegExp(
  'jane|private|secret|hunter|ter2',
  caseSensitive: false,
);

void main() {
  tearDownAll(report.write);

  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('dacx-log-'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// What a user gets who copies the log: the message, then the same text as
  /// a detail.
  (String, String) export(String text) {
    final log = DebugLogService(isEnabled: () => true);
    addTearDown(log.dispose);
    String take(void Function() write) {
      log.clear();
      write();
      return log.exportText().split('[SYSTEM] e').last;
    }

    return (
      take(
        () => log.log(
          category: DebugLogCategory.system,
          event: 'e',
          message: text,
        ),
      ).replaceFirst(' - ', ''),
      take(
        () => log.log(
          category: DebugLogCategory.system,
          event: 'e',
          details: {'reason': text},
        ),
      ).replaceFirst(' | reason=', ''),
    );
  }

  void hides(String id, Map<String, List<String>> cases) {
    cases.forEach((text, kept) {
      final (message, detail) = export(text);
      for (final out in [message, detail]) {
        expect(out, isNot(contains(_private)), reason: 'from: $text');
        for (final part in kept) {
          expect(out, contains(part), reason: 'from: $text');
        }
      }
    });
    report.pass(id);
  }

  test('M23.1 punctuation in folder names', () {
    hides('M23.1', {
      "Cannot open file, path = '/Users/jane/Dave's Private Folder/a.mp4'": [
        'Cannot open file, path = ',
        '<path:a.mp4>',
      ],
      "path = '/Users/jane/Dogs' Private Folder/a.mp4' (OS Error: No such file, errno = 2)":
          ['<path:a.mp4>', 'errno = 2'],
      'failed: /Users/jane/Films (Private)/a.mp4': ['<path:a.mp4>'],
      'failed: /Users/jane/Films (Private, old)/x; y/secret/a.mp4': [
        '<path:a.mp4>',
      ],
      r'failed: C:\Users\Jane Doe\Tom, Private\a.mp4: Access denied': [
        '<path:a.mp4>',
        'Access denied',
      ],
      r'open "C:\Users\Jane\It'
          "'"
          r's Private (1)\a.mp4" failed': [
        'open "<path:a.mp4>" failed',
      ],
      r"path = '\\nas\Jane's Private\a.mp4'": ['<path:a.mp4>'],
    });
  });

  test('M23.2 paths right after other characters', () {
    hides('M23.2', {
      'open_error:/Users/jane/Films/a.mp4': ['open_error:', '<path:a.mp4>'],
      'load failed </Users/jane/a.mp4>': ['load failed', '<path:a.mp4>'],
      r'load failed <C:\Users\jane\a.mp4>': ['<path:a.mp4>'],
      '{/Users/jane/private/a.mp4}': ['<path:a.mp4>'],
      r'x|C:\Users\jane\a.mp4|y': ['<path:a.mp4>', '|y'],
    });
  });

  test('M23.3 the home folder', () {
    hides('M23.3', {
      '/Users/jane': [],
      'cwd is /home/jane/ (ok)': ['cwd is ', '(ok)'],
      r'cwd is "C:\Users\Jane Doe"': ['cwd is '],
      'cannot list /Users/jane: denied': ['cannot list ', 'denied'],
    });
  });

  test('M23.4 paths written as addresses', () {
    hides('M23.4', {
      'open file://nas/jane/private/a.mp4 failed': ['a.mp4'],
      'open file:/Users/jane/a.mp4': ['a.mp4'],
      'open file:///C:/Users/jane/a.mp4': ['a.mp4'],
      'open smb://jane:hunter@nas/private/a.mp4': ['a.mp4'],
      'open ~/private/a.mp4': ['a.mp4'],
    });
  });

  test('M23.5 names and passwords in addresses', () {
    hides('M23.5', {
      'open https://jane:hun,ter2@cdn.example.com/v.m3u8': [
        'https://cdn.example.com/v.m3u8',
      ],
      'open https://jane:hunter/x@cdn.example.com/v.m3u8': ['v.m3u8'],
      'open https://jane:hunter%zz@cdn.example.com/v.m3u8': [
        'https://cdn.example.com/v.m3u8',
      ],
      'rtsp://jane:hunter@cam.local/stream': ['rtsp://cam.local/stream'],
      'proxy=HTTP://jane:hunter@proxy:8080': ['proxy:8080'],
    });
  });

  test('M23.6 tokens in addresses', () {
    hides('M23.6', {
      'open https://h.example.com/v.m3u8?a=1,b;Signature=SECRET&Key=1': [
        'https://h.example.com/v.m3u8',
      ],
      'https://h.example.com/v.m3u8;jsessionid=SECRET': [
        'https://h.example.com/v.m3u8',
      ],
      "uri='https://h.example.com/v.m3u8?t=(secret)'": ['v.m3u8'],
      'open https://h.example.com/v#secret': ['https://h.example.com/v'],
    });
  });

  test('M23.7 more than one path or address', () {
    hides('M23.7', {
      '[/Users/jane/a.mp4, /Users/jane/private/b.mp4]': [
        '<path:a.mp4>',
        '<path:b.mp4>',
      ],
      "rename '/Users/jane/a.mp4' to '/Users/jane/private/b.mp4' failed": [
        "'<path:a.mp4>' to '<path:b.mp4>' failed",
      ],
      'https://jane:x@a.example.com/1,https://jane:hunter@b.example.com/2': [
        'a.example.com/1',
        'b.example.com/2',
      ],
      'https://a.example.com/1 failed for /Users/jane/private/b.mp4': [
        'https://a.example.com/1 failed for <path:b.mp4>',
      ],
      '/Users/jane/a.mp4 failed\nsee /Users/jane/private/b.mp4\nhttps://a.example.com/?t=secret':
          ['b.mp4', 'a.example.com'],
    });
  });

  test('M23.8 real errors, in the log and in the file on disk', () {
    final folder = p.join(dir.path, "Jane's Private, old (1)");
    final store = ErrorLogStore(p.join(dir.path, 'errors.log'));
    final log = DebugLogService(isEnabled: () => true, errorStore: store);
    addTearDown(log.dispose);
    for (final action in <void Function()>[
      () => File(p.join(folder, 'a.mp4')).openSync(),
      () => File(p.join(folder, 'a.mp4')).renameSync(p.join(folder, 'b.mp4')),
      () => Directory(p.join(folder, 'c')).listSync(),
      () => throw HttpException(
        'refused',
        uri: Uri.parse('https://jane:hunter@h.example.com/v?t=secret'),
      ),
    ]) {
      try {
        action();
        fail('expected an error');
      } on IOException catch (e, stack) {
        log.log(
          category: DebugLogCategory.error,
          event: 'failed',
          message: '$e',
          details: {
            'error': e,
            'file_path': p.join(folder, 'a.mp4'),
            'source': 'https://jane:hunter@h.example.com/a b?t=secret',
            'stack': stack,
          },
          severity: DebugSeverity.error,
        );
      }
    }
    final text = log.exportText();
    final saved = File(p.join(dir.path, 'errors.log')).readAsStringSync();
    for (final out in [text, saved]) {
      expect(out, isNot(contains(_private)));
      expect(out, contains('<path:a.mp4>'));
      expect(out, contains('h.example.com/v'));
    }
    // A detail that is one whole path, with marks that end a path in a text.
    for (final path in [
      '/Users/jane/Films: Private/a.mp4',
      '/home/jane/a <private> | "x"/a.mp4',
    ]) {
      log.clear();
      log.log(
        category: DebugLogCategory.playback,
        event: 'load',
        details: {'source': path, 'target': path},
      );
      expect(
        log.exportText(),
        endsWith('source=<path:a.mp4>, target=<path:a.mp4>'),
      );
    }
    report.pass('M23.8');
  });

  test('M23.9 the useful parts stay', () {
    for (final text in [
      'nothing to hide here, 3/4 done and/or 50% (see #12): ok',
      'chain=scale=1/2,format=yuv420p; ratio 16:9',
      'package:dacx/services/player_service.dart 12:3  PlayerService.open',
      'dart:io/file_impl.dart',
      'https://h.example.com:8443/live/a(1)/v.m3u8, then more',
      'took 1 / 2 s',
      '',
    ]) {
      final (message, detail) = export(text);
      expect(message, text);
      expect(detail, text);
    }
    final (stack, _) = export(
      '#0 open (file:///Users/jane/dacx/lib/a.dart:12:3)\n'
      '#1 run (package:dacx/b.dart:4:5)',
    );
    expect(
      stack,
      r'#0 open (<path:a.dart:12:3>)\n#1 run (package:dacx/b.dart:4:5)',
    );
    final (os, _) = export(
      "Cannot open file, path = '/x/a b.mp4' (OS Error: I/O error, errno = 5)",
    );
    expect(
      os,
      "Cannot open file, path = '<path:a b.mp4>' "
      '(OS Error: I/O error, errno = 5)',
    );
    report.pass('M23.9');
  });
}
