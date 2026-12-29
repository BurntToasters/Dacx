import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'track-cycling',
  expectedIds: [for (var i = 1; i <= 7; i++) 'M17.$i'],
);

const _tracks = Tracks(
  audio: [
    AudioTrack('auto', null, null),
    AudioTrack('no', null, null),
    AudioTrack('1', 'English', 'eng'),
    AudioTrack('2', 'German', 'ger'),
    AudioTrack('3', 'French', 'fre'),
  ],
  subtitle: [
    SubtitleTrack('auto', null, null),
    SubtitleTrack('no', null, null),
    SubtitleTrack('1', 'English', 'eng'),
    SubtitleTrack('2', 'German', 'ger'),
    SubtitleTrack('3', 'Added file', null),
  ],
);

/// Reports its own choice of tracks like mpv: by number in `aid` and `sid`,
/// while the track stream only says "auto".
class _Player extends HeadlessPlayerService {
  String? aid;
  String? sid;
  bool failReads = false;

  @override
  Future<String?> getProperty(String name) async {
    if (name == 'aid' || name == 'sid') {
      if (failReads) throw StateError('engine gone');
      return name == 'aid' ? aid : sid;
    }
    return super.getProperty(name);
  }

  @override
  Future<bool> setAudioTrack(AudioTrack track) async {
    final ok = await super.setAudioTrack(track);
    if (aid != null) aid = track.id;
    return ok;
  }

  @override
  Future<bool> setSubtitleTrack(SubtitleTrack track) async {
    final ok = await super.setSubtitleTrack(track);
    if (sid != null) sid = track.id;
    return ok;
  }

  List<String> get audio => [for (final track in audioTrackCalls) track.id];
  List<String> get subtitles => [
    for (final track in subtitleTrackCalls) track.id,
  ];
}

Future<_Player> _play(WidgetTester tester, {String? aid, String? sid}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = _Player()
    ..aid = aid
    ..sid = sid;
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialLoadedSource: PlayableSource.file('/audit/film.mkv'),
    ),
  );
  await _settle(tester);
  player.emitTracks(_tracks);
  await _settle(tester);
  return player;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _settle(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M17.1 M17.2 V brings back the subtitles that were shown', (
    tester,
  ) async {
    for (final (id, sid) in [('M17.1', '2'), ('M17.2', '3')]) {
      final player = await _play(tester, sid: sid);
      await _press(tester, LogicalKeyboardKey.keyV);
      await _press(tester, LogicalKeyboardKey.keyV);
      expect(player.subtitles, ['no', sid]);
      report.pass(id);
      await _close(tester);
    }
  });

  testWidgets('M17.3 A goes on from the audio track that plays', (
    tester,
  ) async {
    final player = await _play(tester, aid: '2');
    for (var i = 0; i < 3; i++) {
      await _press(tester, LogicalKeyboardKey.keyA);
    }
    expect(player.audio, ['3', '1', '2']);
    report.pass('M17.3');
    await _close(tester);
  });

  testWidgets('M17.4 J goes on from the subtitles that are shown', (
    tester,
  ) async {
    final player = await _play(tester, sid: '2');
    for (var i = 0; i < 3; i++) {
      await _press(tester, LogicalKeyboardKey.keyJ);
    }
    expect(player.subtitles, ['3', 'no', '1']);
    report.pass('M17.4');
    await _close(tester);
  });

  testWidgets('M17.5 without an answer the shortcuts still work', (
    tester,
  ) async {
    for (final fail in [false, true]) {
      final player = await _play(tester);
      player.failReads = fail;
      await _press(tester, LogicalKeyboardKey.keyV);
      await _press(tester, LogicalKeyboardKey.keyV);
      expect(player.subtitles, ['no', '1']);
      await _press(tester, LogicalKeyboardKey.keyA);
      expect(player.audio, hasLength(1));
      expect(tester.takeException(), isNull);
      await _close(tester);
    }
    report.pass('M17.5');
  });

  testWidgets('M17.6 V shows subtitles when the engine chose none', (
    tester,
  ) async {
    final player = await _play(tester, sid: 'no');
    await _press(tester, LogicalKeyboardKey.keyV);
    expect(player.subtitles, ['1']);
    await _press(tester, LogicalKeyboardKey.keyV);
    expect(player.subtitles, ['1', 'no']);
    report.pass('M17.6');
    await _close(tester);
  });

  testWidgets('M17.7 V in a file without subtitles only says so', (
    tester,
  ) async {
    final player = await _play(tester, sid: 'no');
    player.emitTracks(
      Tracks(audio: _tracks.audio, subtitle: _tracks.subtitle.sublist(0, 2)),
    );
    await _settle(tester);
    for (var i = 0; i < 2; i++) {
      await _press(tester, LogicalKeyboardKey.keyV);
      expect(find.text('Subtitles: Off'), findsOneWidget);
    }
    expect(player.subtitles, isEmpty);

    // The next file shows its subtitles.
    player
      ..sid = '1'
      ..emitTracks(_tracks);
    await _settle(tester);
    await _press(tester, LogicalKeyboardKey.keyV);
    expect(player.subtitles, ['no']);
    report.pass('M17.7');
    await _close(tester);
  });
}
