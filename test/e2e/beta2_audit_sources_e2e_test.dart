import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/screenshot_saver.dart';
import 'package:dacx/screens/player/player_screenshot_action.dart';
import 'package:dacx/services/bookmark_service.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/playlist_service.dart';

import '../support/audit9_report.dart';
import '../support/beta2_audit_sources_support.dart';
import '../support/player_screen_harness.dart';

final report = _SourcesReport();

final class _SourcesReport extends Audit9Report {
  _SourcesReport()
    : super('sources', expectedIds: [for (var i = 1; i <= 22; i++) 'B2-S$i']);

  @override
  String get filePrefix => 'beta2';

  @override
  String get schemaId => 'dacx.e2e.beta2.sources.v1';
}

Locale get _en => const Locale('en');

void _noopPlayerLog(
  String event, {
  DebugLogCategory category = DebugLogCategory.playback,
  String? message,
  Map<String, Object?> details = const {},
  String? Function()? messageBuilder,
  Map<String, Object?> Function()? detailsBuilder,
  DebugSeverity severity = DebugSeverity.info,
}) {}

List<String> _values(PlaylistService playlist) => [
  for (final source in playlist.items) source.value,
];

PlayerScreenshotAction _screenshotAction(
  SourceAuditRig rig, {
  required List<String> osd,
  required List<String> messages,
}) => PlayerScreenshotAction(
  settings: rig.settings,
  playerService: rig.player,
  player: rig.state,
  sourceLoad: rig.coordinator,
  log: _noopPlayerLog,
  isMounted: () => true,
  l10n: () => lookupAppLocalizations(_en),
  showOsd: osd.add,
  showMessage: messages.add,
  operationForTesting: () => null,
);

List<File> _filesIn(Directory dir) {
  if (!dir.existsSync()) return const <File>[];
  return dir.listSync().whereType<File>().toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);

  group('replace-and-play queue intent', () {
    test(
      'B2-S1 a user clear while a candidate opens is not replaced',
      () async {
        final rig = await createSourceAuditRig();
        rig.playlist.replace(['/media/previous.mp3']);
        rig.player.holdOpen();
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/new-a.mp3'),
          PlayableSource.file('/media/new-b.mp3'),
        ], playNow: true);
        await waitForSource(() => rig.player.openStarted!.isCompleted);

        rig.playlist.clear();
        rig.player.releaseOpen();
        await waitForQueueIdle(rig);

        expect(rig.playlist.items, isEmpty);
        expect(rig.player.openAttemptPaths, ['/media/new-a.mp3']);
        expect(rig.state.currentSource, isNull);
        expect(rig.player.stopCount, 1);
        report.pass('B2-S1');
      },
    );

    test(
      'B2-S2 a reorder during a failed retry stops later attempts',
      () async {
        final rig = await createSourceAuditRig();
        rig.playlist.replace(['/media/one.mp3', '/media/two.mp3']);
        rig.player
          ..failOpenPaths(['/media/bad.mp3'])
          ..holdOpen();
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/bad.mp3'),
          PlayableSource.file('/media/good.mp3'),
        ], playNow: true);
        await waitForSource(() => rig.player.openStarted!.isCompleted);

        rig.playlist.moveItem(0, 1);
        rig.player.releaseOpen();
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), ['/media/two.mp3', '/media/one.mp3']);
        expect(rig.player.openAttemptPaths, ['/media/bad.mp3']);
        report.pass('B2-S2');
      },
    );

    test('B2-S3 an append during a candidate open is preserved', () async {
      final rig = await createSourceAuditRig();
      rig.playlist.replace(['/media/previous.mp3']);
      rig.player.holdOpen();
      rig.coordinator.enqueueSources([
        PlayableSource.file('/media/new.mp3'),
      ], playNow: true);
      await waitForSource(() => rig.player.openStarted!.isCompleted);

      rig.playlist.addAll(['/media/user-added.mp3']);
      rig.player.releaseOpen();
      await waitForQueueIdle(rig);

      expect(_values(rig.playlist), [
        '/media/previous.mp3',
        '/media/user-added.mp3',
      ]);
      report.pass('B2-S3');
    });

    test('B2-S4 stop during a candidate open is not undone', () async {
      final rig = await createSourceAuditRig();
      rig.playlist.replace(['/media/previous.mp3']);
      rig.player.holdOpen();
      rig.coordinator.enqueueSources([
        PlayableSource.file('/media/new.mp3'),
      ], playNow: true);
      await waitForSource(() => rig.player.openStarted!.isCompleted);

      unawaited(rig.coordinator.stopPlaybackAndResetUi());
      rig.player.releaseOpen();
      await waitForQueueIdle(rig);
      await drainSourceQueue();

      expect(_values(rig.playlist), ['/media/previous.mp3']);
      expect(rig.player.stopCount, 1);
      report.pass('B2-S4');
    });

    test('B2-S5 a normal batch still commits the queue at item zero', () async {
      final rig = await createSourceAuditRig();
      rig.coordinator.enqueueSources([
        PlayableSource.file('/media/first.mp3'),
        PlayableSource.file('/media/second.mp3'),
      ], playNow: true);
      await waitForQueueIdle(rig);

      expect(_values(rig.playlist), ['/media/first.mp3', '/media/second.mp3']);
      expect(rig.playlist.index, 0);
      expect(rig.player.openCalls.map((call) => call.path), [
        '/media/first.mp3',
      ]);
      report.pass('B2-S5');
    });

    test('B2-S6 a later opened candidate keeps its start index', () async {
      final rig = await createSourceAuditRig();
      rig.player.failOpenPaths(['/media/bad.mp3']);
      rig.coordinator.enqueueSources([
        PlayableSource.file('/media/bad.mp3'),
        PlayableSource.file('/media/good.mp3'),
      ], playNow: true);
      await waitForQueueIdle(rig);

      expect(_values(rig.playlist), ['/media/bad.mp3', '/media/good.mp3']);
      expect(rig.playlist.index, 1);
      expect(rig.player.openAttemptPaths, [
        '/media/bad.mp3',
        '/media/good.mp3',
      ]);
      report.pass('B2-S6');
    });

    test(
      'B2-S14 a fully failed batch leaves the previous queue intact',
      () async {
        final rig = await createSourceAuditRig();
        rig.playlist.replace(['/media/previous.mp3']);
        rig.player.failOpenPaths(['/media/bad-a.mp3', '/media/bad-b.mp3']);
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/bad-a.mp3'),
          PlayableSource.file('/media/bad-b.mp3'),
        ], playNow: true);
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), ['/media/previous.mp3']);
        expect(rig.playlist.index, 0);
        expect(rig.player.openAttemptPaths, [
          '/media/bad-a.mp3',
          '/media/bad-b.mp3',
        ]);
        report.pass('B2-S14');
      },
    );

    test('B2-S15 the newest of two queued replacements wins', () async {
      final rig = await createSourceAuditRig();
      rig.playlist.replace(['/media/previous.mp3']);
      rig.player.holdOpen();
      rig.coordinator.enqueueSources([
        PlayableSource.file('/media/older.mp3'),
      ], playNow: true);
      rig.coordinator.enqueueSources([
        PlayableSource.file('/media/newer.mp3'),
      ], playNow: true);
      await waitForSource(() => rig.player.openStarted!.isCompleted);

      rig.player.releaseOpen();
      await waitForQueueIdle(rig);

      expect(_values(rig.playlist), ['/media/newer.mp3']);
      expect(rig.player.openAttemptPaths, ['/media/newer.mp3']);
      report.pass('B2-S15');
    });

    test(
      'B2-S16 a newer replacement requested mid-open supersedes the older',
      () async {
        final rig = await createSourceAuditRig();
        rig.playlist.replace(['/media/previous.mp3']);
        rig.player.holdOpen();
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/older.mp3'),
        ], playNow: true);
        await waitForSource(() => rig.player.openStarted!.isCompleted);

        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/newer.mp3'),
        ], playNow: true);
        rig.player.releaseOpen();
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), ['/media/newer.mp3']);
        expect(rig.player.openAttemptPaths, [
          '/media/older.mp3',
          '/media/newer.mp3',
        ]);
        expect(rig.player.openCalls.map((call) => call.path), [
          '/media/older.mp3',
          '/media/newer.mp3',
        ]);
        report.pass('B2-S16');
      },
    );

    test(
      'B2-S17 a predecessor sync does not cancel a newer replacement',
      () async {
        final rig = await createSourceAuditRig();
        final gate = Completer<void>();
        unawaited(rig.playback.loadQueue.enqueue(() => gate.future));
        unawaited(
          rig.coordinator.loadSource(
            PlayableSource.file('/media/predecessor.mp3'),
          ),
        );
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/replacement.mp3'),
        ], playNow: true);
        gate.complete();
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), ['/media/replacement.mp3']);
        expect(rig.player.openCalls.map((call) => call.path), [
          '/media/predecessor.mp3',
          '/media/replacement.mp3',
        ]);
        report.pass('B2-S17');
      },
    );

    test(
      'B2-S18 a predecessor rollback does not cancel a newer replacement',
      () async {
        final rig = await createSourceAuditRig();
        rig.playlist.replace(['/media/previous.mp3']);
        rig.player.failOpenPaths(['/media/predecessor-bad.mp3']);
        final gate = Completer<void>();
        unawaited(rig.playback.loadQueue.enqueue(() => gate.future));
        unawaited(
          rig.coordinator.loadSource(
            PlayableSource.file('/media/predecessor-bad.mp3'),
          ),
        );
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/replacement.mp3'),
        ], playNow: true);
        gate.complete();
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), ['/media/replacement.mp3']);
        report.pass('B2-S18');
      },
    );

    test(
      'B2-S19 a predecessor advance does not cancel a newer replacement',
      () async {
        final rig = await createSourceAuditRig();
        rig.playlist.replace(['/media/one.mp3', '/media/two.mp3']);
        final gate = Completer<void>();
        unawaited(rig.playback.loadQueue.enqueue(() => gate.future));
        unawaited(rig.coordinator.advancePlaylist(1));
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/replacement.mp3'),
        ], playNow: true);
        gate.complete();
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), ['/media/replacement.mp3']);
        report.pass('B2-S19');
      },
    );

    test(
      'B2-S20 an edited queue reconciles playback to its current source',
      () async {
        final rig = await createSourceAuditRig();
        rig.playlist.replace(['/media/retained.mp3', '/media/other.mp3']);
        rig.player.holdOpen();
        rig.coordinator.enqueueSources([
          PlayableSource.file('/media/candidate.mp3'),
        ], playNow: true);
        await waitForSource(() => rig.player.openStarted!.isCompleted);

        rig.playlist.addAll(['/media/appended.mp3']);
        rig.player.releaseOpen();
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), [
          '/media/retained.mp3',
          '/media/other.mp3',
          '/media/appended.mp3',
        ]);
        expect(rig.playlist.current?.value, '/media/retained.mp3');
        expect(rig.state.currentSource?.value, '/media/retained.mp3');
        expect(rig.player.openCalls.map((call) => call.path), [
          '/media/candidate.mp3',
          '/media/retained.mp3',
        ]);
        report.pass('B2-S20');
      },
    );

    test(
      'B2-S22 a missing retained source stops the canceled candidate',
      () async {
        final temp = Directory.systemTemp.createTempSync(
          'dacx-src-missing-retained-',
        );
        addTearDown(() => temp.deleteSync(recursive: true));
        final candidate = File(p.join(temp.path, 'candidate.mp3'))
          ..writeAsBytesSync(const <int>[]);
        final missing = p.join(temp.path, 'missing-retained.mp3');
        final rig = await createSourceAuditRig(headlessMedia: false);
        rig.playlist.replace([missing]);
        rig.player.holdOpen();
        rig.coordinator.enqueueSources([
          PlayableSource.file(candidate.path),
        ], playNow: true);
        await waitForSource(() => rig.player.openStarted!.isCompleted);

        rig.playlist.addAll(['/media/appended.mp3']);
        rig.player.releaseOpen();
        await waitForQueueIdle(rig);

        expect(_values(rig.playlist), [missing, '/media/appended.mp3']);
        expect(rig.state.currentSource, isNull);
        expect(rig.player.stopCount, 1);
        expect(rig.player.openAttemptPaths, [candidate.path]);
        report.pass('B2-S22');
      },
    );
  });

  group('covering bookmark resolution', () {
    test('B2-S7 a descendant is rebased under the resolved folder', () async {
      final temp = Directory.systemTemp.createTempSync('dacx-src-bm-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final oldRoot = p.join(temp.path, 'old-folder');
      final newRoot = Directory(p.join(temp.path, 'new-folder'))..createSync();
      final rebased = touchSource(newRoot, p.join('sub', 'clip.mp4'));
      final requested = p.join(oldRoot, 'sub', 'clip.mp4');
      final mock = BookmarkChannelMock()
        ..addResolution(
          bookmark: 'folder-bm',
          path: newRoot.path,
          token: 'tok-folder',
        )
        ..install();
      final rig = await createSourceAuditRig();
      rig.settings.setFileBookmark(oldRoot, 'folder-bm');

      final scoped = await rig.coordinator.resolveBookmarkScope(requested);
      if (Platform.isMacOS) {
        expect(scoped.path, rebased);
        expect(scoped.token, 'tok-folder');
        if (scoped.token != null) {
          await BookmarkService.stop(scoped.token!);
        }

        rig.coordinator.enqueueSources([
          PlayableSource.file(requested),
        ], playNow: true);
        await waitForQueueIdle(rig);
        expect(rig.player.openCalls.map((call) => call.path), [rebased]);
        rig.coordinator.releaseActiveBookmark();
        await drainSourceQueue();
        expect(mock.stoppedTokens, contains('tok-folder'));
      } else {
        expect(scoped.path, requested);
        expect(scoped.token, isNull);
      }
      report.pass('B2-S7');
    });

    test('B2-S8 a traversal suffix is never rebased into the scope', () async {
      final temp = Directory.systemTemp.createTempSync('dacx-src-bm-bad-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final oldRoot = p.join(temp.path, 'old-folder');
      final newRoot = Directory(p.join(temp.path, 'new-folder'))..createSync();
      final requested = '$oldRoot/../escape/clip.mp4';
      BookmarkChannelMock()
        ..addResolution(
          bookmark: 'folder-bm',
          path: newRoot.path,
          token: 'tok-folder',
        )
        ..install();
      final rig = await createSourceAuditRig();
      rig.settings.setFileBookmark(oldRoot, 'folder-bm');

      final scoped = await rig.coordinator.resolveBookmarkScope(requested);
      expect(scoped.path, requested);
      expect(scoped.path.startsWith(newRoot.path), isFalse);
      expect(scoped.token, Platform.isMacOS ? 'tok-folder' : isNull);
      if (scoped.token != null) {
        await BookmarkService.stop(scoped.token!);
      }
      report.pass('B2-S8');
    });

    test(
      'B2-S21 POSIX backslashes stay literal when rebasing a descendant',
      () async {
        final temp = Directory.systemTemp.createTempSync('dacx-src-bm-slash-');
        addTearDown(() => temp.deleteSync(recursive: true));
        final oldRoot = p.join(temp.path, 'old-folder');
        final newRoot = Directory(p.join(temp.path, 'new-folder'))
          ..createSync();
        const literalName = r'AC\DC.mp4';
        final expected = File(p.join(newRoot.path, literalName));
        if (Platform.isMacOS) {
          expected.writeAsBytesSync(const <int>[]);
        }
        final requested = p.join(oldRoot, literalName);
        BookmarkChannelMock()
          ..addResolution(
            bookmark: 'folder-bm',
            path: newRoot.path,
            token: 'tok-folder',
          )
          ..install();
        final rig = await createSourceAuditRig();
        rig.settings.setFileBookmark(oldRoot, 'folder-bm');

        final scoped = await rig.coordinator.resolveBookmarkScope(requested);
        if (Platform.isMacOS) {
          expect(scoped.path, expected.path);
          expect(scoped.path, contains(literalName));
          if (scoped.token != null) {
            await BookmarkService.stop(scoped.token!);
          }

          rig.coordinator.enqueueSources([
            PlayableSource.file(requested),
          ], playNow: true);
          await waitForQueueIdle(rig);
          expect(rig.player.openCalls.map((call) => call.path), [
            expected.path,
          ]);
          rig.coordinator.releaseActiveBookmark();
          await drainSourceQueue();
        } else {
          expect(scoped.path, requested);
          expect(scoped.token, isNull);
        }
        report.pass('B2-S21');
      },
    );
  });

  group('screenshot destination scopes', () {
    late Directory temp;
    late Directory defaultDir;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('dacx-src-shots-');
      defaultDir = Directory(p.join(temp.path, 'Pictures', 'Dacx'))
        ..createSync(recursive: true);
      ScreenshotSaver.defaultDirectoryOverride = () => defaultDir.path;
    });

    tearDown(() {
      ScreenshotSaver.defaultDirectoryOverride = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test(
      'B2-S9 a bookmarked custom folder saves in its resolved scope',
      () async {
        final oldShots = p.join(temp.path, 'old-shots');
        final newShots = Directory(p.join(temp.path, 'new-shots'))
          ..createSync();
        final mock = BookmarkChannelMock()
          ..addResolution(
            bookmark: 'bm:shots',
            path: newShots.path,
            token: 'tok-shots',
          )
          ..install();
        final rig = await createSourceAuditRig();
        rig.settings.screenshotDir = oldShots;
        rig.settings.setFileBookmark(oldShots, 'bm:shots');
        rig.state.currentSource = PlayableSource.file('/media/clip.mkv');
        rig.player.screenshotBytes = Uint8List.fromList(const [1, 2, 3]);
        final osd = <String>[];
        final messages = <String>[];

        await _screenshotAction(rig, osd: osd, messages: messages).take();

        final l10n = lookupAppLocalizations(_en);
        expect(osd, contains(l10n.osdScreenshotSaved));
        if (Platform.isMacOS) {
          expect(_filesIn(newShots), hasLength(1));
          expect(_filesIn(defaultDir), isEmpty);
          expect(Directory(oldShots).existsSync(), isFalse);
          expect(mock.stoppedTokens, contains('tok-shots'));
        } else {
          // Without native scopes the missing configured folder keeps audit
          // 9's fallback instead of treating bookmark metadata as authority.
          expect(Directory(oldShots).existsSync(), isFalse);
          expect(_filesIn(defaultDir), hasLength(1));
        }
        report.pass('B2-S9');
      },
    );

    test(
      'B2-S10 a missing bookmarked custom folder never falls back',
      () async {
        final blocker = File(p.join(temp.path, 'blocker'))
          ..writeAsStringSync('x');
        final configured = p.join(blocker.path, 'shots');
        BookmarkChannelMock().install();
        final rig = await createSourceAuditRig();
        rig.settings.screenshotDir = configured;
        rig.settings.setFileBookmark(configured, 'bm:missing-shots');
        rig.state.currentSource = PlayableSource.file('/media/clip.mkv');
        rig.player.screenshotBytes = Uint8List.fromList(const [1, 2, 3]);
        final osd = <String>[];
        final messages = <String>[];

        await _screenshotAction(rig, osd: osd, messages: messages).take();

        final l10n = lookupAppLocalizations(_en);
        if (Platform.isMacOS) {
          expect(osd, contains(l10n.osdScreenshotSaveFailed));
          expect(messages, contains(l10n.snackScreenshotDirInaccessible));
          expect(_filesIn(defaultDir), isEmpty);
          expect(Directory(configured).existsSync(), isFalse);
          expect(rig.settings.fileBookmark(configured), 'bm:missing-shots');

          // A second click must keep the configured grant and fail the same
          // way instead of silently writing to the default Pictures folder.
          final secondOsd = <String>[];
          final secondMessages = <String>[];
          await _screenshotAction(
            rig,
            osd: secondOsd,
            messages: secondMessages,
          ).take();
          expect(secondOsd, contains(l10n.osdScreenshotSaveFailed));
          expect(secondMessages, contains(l10n.snackScreenshotDirInaccessible));
          expect(_filesIn(defaultDir), isEmpty);
          expect(rig.settings.fileBookmark(configured), 'bm:missing-shots');
        } else {
          expect(osd, contains(l10n.osdScreenshotSaved));
          expect(_filesIn(defaultDir), hasLength(1));
          expect(Directory(configured).existsSync(), isFalse);
        }
        report.pass('B2-S10');
      },
    );

    test(
      'B2-S11 an unbookmarked missing folder keeps the legacy fallback',
      () async {
        final configured = p.join(temp.path, 'legacy-missing-shots');
        final rig = await createSourceAuditRig();
        rig.settings.screenshotDir = configured;
        rig.state.currentSource = PlayableSource.file('/media/clip.mkv');
        rig.player.screenshotBytes = Uint8List.fromList(const [1, 2, 3]);
        final osd = <String>[];
        final messages = <String>[];

        await _screenshotAction(rig, osd: osd, messages: messages).take();

        final l10n = lookupAppLocalizations(_en);
        expect(osd, contains(l10n.osdScreenshotSaved));
        expect(Directory(configured).existsSync(), isFalse);
        expect(_filesIn(defaultDir), hasLength(1));
        report.pass('B2-S11');
      },
    );
  });

  group('missing-file checks', () {
    test('B2-S12 a caller predicate keeps concurrent queue edits', () async {
      final playlist = PlaylistService()
        ..replace(['/media/keep.mp3', '/media/missing.mp3']);
      addTearDown(playlist.dispose);
      final started = Completer<void>();
      final release = Completer<void>();
      final pending = playlist.removeMissingFiles(
        existingFiles: (paths) async {
          if (!started.isCompleted) started.complete();
          await release.future;
          return <String>{paths.first};
        },
      );
      await started.future;
      playlist.addAll(['/media/added.mp3']);
      release.complete();

      expect(await pending, 1);
      expect(_values(playlist), ['/media/keep.mp3', '/media/added.mp3']);
      report.pass('B2-S12');
    });

    test('B2-S13 the coordinator probe keeps a sandboxed bookmark', () async {
      final temp = Directory.systemTemp.createTempSync('dacx-src-missing-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final oldRoot = p.join(temp.path, 'old-folder');
      final newRoot = Directory(p.join(temp.path, 'new-folder'))..createSync();
      final moved = touchSource(newRoot, p.join('sub', 'clip.mp3'));
      final queued = p.join(oldRoot, 'sub', 'clip.mp3');
      final mock = BookmarkChannelMock()
        ..addResolution(
          bookmark: 'folder-bm',
          path: newRoot.path,
          token: 'tok-folder',
        )
        ..install();
      final rig = await createSourceAuditRig();
      rig.settings.setFileBookmark(oldRoot, 'folder-bm');
      rig.playlist.replace([queued]);

      final plain = PlaylistService()..replace([queued]);
      addTearDown(plain.dispose);

      if (Platform.isMacOS) {
        expect(await plain.removeMissingFiles(), 1);
        expect(await rig.coordinator.removeMissingQueueFiles(), 0);
        expect(_values(rig.playlist), [queued]);
        expect(mock.stoppedTokens, contains('tok-folder'));
        expect(File(moved).existsSync(), isTrue);
      } else {
        expect(await plain.removeMissingFiles(), 1);
        expect(await rig.coordinator.removeMissingQueueFiles(), 1);
      }
      report.pass('B2-S13');
    });
  });
}
