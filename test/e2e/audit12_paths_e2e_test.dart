import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/drop_path_batch_policy.dart';
import 'package:dacx/playback/m3u_playlist.dart';
import 'package:dacx/playback/player_path_utils.dart';
import 'package:dacx/playback/source_load_validation_policy.dart';

import '../support/audit12_report.dart';

final report = Audit12Report(
  'paths',
  expectedIds: ['M1.1', 'M1.2', 'M1.3', 'M1.4'],
);

/// Network paths whose first two characters are each `/` or `\`.
const _mixedSlashUnc = [
  r'/\host\share\a.mp3',
  r'\/host/share/a.mp3',
  r'/\/host',
];

void main() {
  tearDownAll(report.write);

  test('M1.1 mixed-slash UNC paths are UNC and need allowUnc', () {
    for (final path in _mixedSlashUnc) {
      expect(PlayerPathUtils.isUncPath(path), isTrue, reason: path);
      expect(PlayerPathUtils.isUnsafeOpenPath(path), isTrue, reason: path);
      expect(
        PlayerPathUtils.isUnsafeOpenPath(path, allowUnc: true),
        isFalse,
        reason: path,
      );
    }
    report.pass('M1.1');
  });

  test('M1.2 device paths are refused even with allowUnc', () {
    const devicePaths = [
      '//./pipe/x',
      r'\\.\pipe\x',
      r'/\.\pipe\x',
      '//?/C:/media/a.mp3',
    ];
    for (final path in devicePaths) {
      expect(PlayerPathUtils.isUnsafeOpenPath(path), isTrue, reason: path);
      expect(
        PlayerPathUtils.isUnsafeOpenPath(path, allowUnc: true),
        isTrue,
        reason: path,
      );
    }
    // Extended UNC names a network share, not a device.
    expect(
      PlayerPathUtils.isUnsafeOpenPath(
        '//?/UNC/server/share/a.mp3',
        allowUnc: true,
      ),
      isFalse,
    );
    report.pass('M1.2');
  });

  test('M1.3 POSIX and drive-letter paths are not UNC', () {
    const localPaths = ['///usr/a.mp3', '/usr/a.mp3', r'C:\a.mp3', '//'];
    for (final path in localPaths) {
      expect(PlayerPathUtils.isUncPath(path), isFalse, reason: path);
    }
    expect(PlayerPathUtils.isUnsafeOpenPath('/usr/a.mp3'), isFalse);
    expect(PlayerPathUtils.isUnsafeOpenPath(r'C:\a.mp3'), isFalse);
    report.pass('M1.3');
  });

  test('M1.4 playlist, drop and forwarded callers refuse M1.1 paths', () {
    for (final path in _mixedSlashUnc) {
      expect(M3uPlaylist.parse('#EXTM3U\n$path\n'), isEmpty, reason: path);
      expect(
        M3uPlaylist.parse('#EXTM3U\n$path\n', baseDir: '/music'),
        isEmpty,
        reason: path,
      );
      expect(
        M3uPlaylist.parse('[playlist]\nFile1=$path\n', baseDir: '/music'),
        isEmpty,
        reason: path,
      );

      final batch = DropPathBatchPolicy.fromRawPaths(
        rawPaths: [path],
        windows: true,
      );
      expect(batch.isEmpty, isTrue, reason: path);
      expect(batch.skippedCount, 1, reason: path);

      final result = SourceLoadValidationPolicy.validateRequest(
        source: PlayableSource.file(path),
        trimmedValue: path,
        origin: SourceOrigin.forwarded,
      );
      expect(
        result.failure,
        SourceLoadValidationFailure.unsafePath,
        reason: path,
      );
    }
    report.pass('M1.4');
  });
}
