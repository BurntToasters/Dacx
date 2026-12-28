import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/open_file_bridge.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'slow-open',
  expectedIds: [for (var i = 1; i <= 8; i++) 'M11.$i'],
);

const _film = '/audit/film.mkv';
const _other = '/audit/other.mkv';
const _length = Duration(hours: 2);
const _saved = Duration(minutes: 10);

/// Longer than the second that a load waits for the length.
const _slow = 1500;

class _Player extends HeadlessPlayerService {
  final seeks = <Duration>[];
  Completer<void>? openGate;

  @override
  Future<void> seek(Duration position) {
    seeks.add(position);
    return super.seek(position);
  }

  @override
  Future<void> open(
    String filePath, {
    bool play = true,
    bool allowUnc = false,
  }) async {
    await openGate?.future;
    await super.open(filePath, play: play, allowUnc: allowUnc);
  }
}

class _Rig {
  _Rig(this.tester, this.player, this.settings, this.commands);

  final WidgetTester tester;
  final _Player player;
  final SettingsService settings;
  final StreamController<MediaSessionCommand> commands;

  Duration? saved(String path) {
    final ms = settings.resumePositionFor(path);
    return ms == null ? null : Duration(milliseconds: ms);
  }

  Future<void> wait(int ms) async {
    for (var elapsed = 0; elapsed < ms; elapsed += 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> emit({
    Duration? length,
    Duration? position,
    bool? playing,
  }) async {
    if (position != null) player.emitPosition(position);
    if (length != null) player.emitDuration(length);
    if (playing != null) player.emitPlaying(playing);
    await wait(100);
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await wait(1000);
  }
}

Future<_Rig> _open(
  WidgetTester tester, {
  Map<String, Duration> saved = const {_film: _saved},
  int waitMs = _slow,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  for (final MapEntry(:key, :value) in saved.entries) {
    services.settings.saveResumePosition(key, value.inMilliseconds);
  }
  final player = _Player();
  final commands = StreamController<MediaSessionCommand>.broadcast();
  addTearDown(commands.close);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialPlaylistSources: [
        PlayableSource.file(_film),
        PlayableSource.file(_other),
      ],
      initialPendingLoad: PlayableSource.file(_film),
      mediaSessionCommandsForTesting: commands,
    ),
  );
  final rig = _Rig(tester, player, services.settings, commands);
  await rig.wait(waitMs);
  expect(player.openCalls.single.path, _film);
  return rig;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M11.1 M11.6 a late length still resumes, then saving goes on', (
    tester,
  ) async {
    final rig = await _open(tester);
    expect(rig.player.seeks, isEmpty);
    await rig.emit(length: _length);
    expect(rig.player.seeks, [_saved]);
    await rig.emit(length: _length);
    expect(rig.player.seeks, [_saved], reason: 'resumes only once');
    report.pass('M11.1');

    const later = Duration(minutes: 12);
    await rig.emit(position: later);
    await rig.emit(playing: false);
    expect(rig.saved(_film), later);
    report.pass('M11.6');
    await rig.close();
  });

  testWidgets('M11.2 nothing overwrites the saved position while waiting', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.emit(position: const Duration(seconds: 36));
    await rig.wait(12000);
    expect(rig.saved(_film), _saved, reason: 'periodic save');
    await rig.emit(playing: false);
    expect(rig.saved(_film), _saved, reason: 'pause');
    await rig.close();
    expect(rig.saved(_film), _saved, reason: 'close');
    report.pass('M11.2');
  });

  testWidgets('M11.3 another file opened during the wait is left alone', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.commands.add(const MediaSessionCommand('next', null));
    await rig.wait(_slow);
    expect(rig.player.openCalls.last.path, _other);
    await rig.emit(length: _length);
    expect(rig.player.seeks, isEmpty);
    expect(rig.saved(_film), _saved);
    await rig.emit(position: const Duration(minutes: 3));
    await rig.emit(playing: false);
    expect(rig.saved(_other), const Duration(minutes: 3));
    expect(rig.saved(_film), _saved);
    report.pass('M11.3');
    await rig.close();
  });

  testWidgets('M11.4 a seek during the wait wins over the late resume', (
    tester,
  ) async {
    final rig = await _open(tester);
    const chosen = Duration(minutes: 20);
    rig.commands.add(MediaSessionCommand('seek', chosen.inMilliseconds));
    await rig.wait(100);
    expect(rig.player.seeks, [chosen]);
    await rig.emit(length: _length);
    expect(rig.player.seeks, [chosen]);
    report.pass('M11.4');
    await rig.close();
  });

  testWidgets('M11.5 a late length clears a position close to the end', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      saved: {_film: _length - const Duration(seconds: 5)},
    );
    await rig.emit(length: _length);
    expect(rig.player.seeks, isEmpty);
    expect(rig.saved(_film), isNull);
    report.pass('M11.5');
    await rig.close();
  });

  testWidgets('M11.7 opening the same file while it opens keeps it playing', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('dacx-slow-open-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'film.mkv'))..writeAsBytesSync([0]);
    PlayerScreenHarness.configureDesktopViewport(tester);
    final services = await PlayerScreenHarness.createServices();
    final player = _Player()..openGate = Completer<void>();
    MockStreamHandlerEventSink? openWith;
    const events = EventChannel(OpenFileBridge.eventChannelName);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, sink) {
          openWith = sink;
        },
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(events, null));
    await tester.pumpWidget(
      PlayerScreenHarness.wrap(
        settings: services.settings,
        debugLog: services.debugLog,
        updates: services.updates,
        playerService: player,
        initialPendingLoad: PlayableSource.file(file.path),
      ),
    );
    final rig = _Rig(tester, player, services.settings, StreamController());
    await rig.wait(500);
    expect(player.openCalls, isEmpty, reason: 'still opening');
    openWith!.success(file.path);
    await rig.wait(1000);
    player.openGate!.complete();
    await rig.wait(1500);
    expect(player.openCalls, hasLength(1));
    expect(player.playPauseInvocations, 0, reason: 'a toggle would pause it');
    expect(find.byTooltip('Pause'), findsOneWidget);
    report.pass('M11.7');
    await rig.close();
  });

  testWidgets('M11.8 a length known only after minutes does not jump back', (
    tester,
  ) async {
    final rig = await _open(tester, saved: {_film: const Duration(minutes: 1)});
    await rig.emit(position: const Duration(minutes: 4));
    await rig.emit(length: _length);
    expect(rig.player.seeks, isEmpty);
    await rig.emit(position: const Duration(minutes: 5));
    await rig.emit(playing: false);
    expect(rig.saved(_film), const Duration(minutes: 5));
    report.pass('M11.8');
    await rig.close();
  });
}
