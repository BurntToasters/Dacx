import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:dacx/l10n/app_localizations_en.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/widgets/media_info_dialog.dart';

import '../support/audit10_report.dart';
import '../support/player_screen_harness.dart';

final _l10n = AppLocalizationsEn();

final report = Audit10Report(
  'media-info',
  expectedIds: const ['M16.1', 'M16.2', 'M16.3', 'M16.4'],
);

/// Fails reads of the named properties, as a broken libmpv read would.
class _FailingReadPlayer extends HeadlessPlayerService {
  _FailingReadPlayer(this.failing);

  final Set<String> failing;

  @override
  Future<String?> getProperty(String name) async {
    if (failing.contains(name)) throw StateError('read failed: $name');
    return super.getProperty(name);
  }
}

const _videoTracks = Tracks(
  audio: [AudioTrack('1', 'English', null)],
  video: [VideoTrack('1', 'Video', null)],
  subtitle: [],
);

const _audioOnlyTracks = Tracks(
  audio: [AudioTrack('1', 'English', null)],
  video: [],
  subtitle: [],
);

Future<void> _pumpScreen(
  WidgetTester tester,
  HeadlessPlayerService player, {
  required String path,
  required Tracks tracks,
  Map<String, String> properties = const {},
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  for (final entry in properties.entries) {
    await player.setProperty(entry.key, entry.value);
  }
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialLoadedSource: PlayableSource.file(path),
    ),
  );
  await tester.pump();
  await tester.pump();
  player.emitTracks(tracks);
  await tester.pump();
  await tester.pump();
}

Future<void> _openMediaInfo(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
  await tester.pumpAndSettle();
  expect(find.byType(MediaInfoDialog), findsOneWidget);
}

/// Text of the value column in the dialog row labelled [label].
String _value(WidgetTester tester, String label) {
  final row = find
      .ancestor(of: find.text(label), matching: find.byType(Row))
      .first;
  final value = find.descendant(of: row, matching: find.byType(SelectableText));
  return tester.widget<SelectableText>(value).data!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M16.1 new rows show their values when mpv reports them', (
    tester,
  ) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(
      tester,
      player,
      path: '/audit/clip.mkv',
      tracks: _videoTracks,
      properties: const {
        'video-format': 'h264',
        'audio-codec-name': 'aac',
        'audio-bitrate': '128000',
        'audio-params/samplerate': '44100',
        'audio-params/channel-count': '2',
        'container-fps': '23.976',
        'file-size': '5242880',
      },
    );
    await _openMediaInfo(tester);
    expect(_value(tester, _l10n.mediaInfoVideoCodec), 'h264');
    expect(_value(tester, _l10n.mediaInfoAudioCodec), 'aac');
    expect(_value(tester, _l10n.mediaInfoBitrate), '128 kbps');
    expect(_value(tester, _l10n.mediaInfoSampleRate), '44.1 kHz');
    expect(_value(tester, _l10n.mediaInfoChannels), '2');
    expect(_value(tester, _l10n.mediaInfoFrameRate), '23.976');
    expect(_value(tester, _l10n.mediaInfoFileSize), '5.0 MB');
    expect(tester.takeException(), isNull);
    report.pass('M16.1');
  });

  testWidgets('M16.1 missing or blank rows show Unknown, not blank', (
    tester,
  ) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(
      tester,
      player,
      path: '/audit/clip.mkv',
      tracks: _videoTracks,
      properties: const {'audio-codec-name': '   ', 'file-size': ''},
    );
    await _openMediaInfo(tester);
    for (final label in [
      _l10n.mediaInfoVideoCodec,
      _l10n.mediaInfoAudioCodec,
      _l10n.mediaInfoBitrate,
      _l10n.mediaInfoSampleRate,
      _l10n.mediaInfoChannels,
      _l10n.mediaInfoFrameRate,
      _l10n.mediaInfoFileSize,
    ]) {
      expect(_value(tester, label), _l10n.mediaInfoUnknown, reason: label);
    }
    expect(tester.takeException(), isNull);
    report.pass('M16.1');
  });

  testWidgets('M16.2 video rows are hidden for an audio file', (tester) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(
      tester,
      player,
      path: '/audit/song.mp3',
      tracks: _audioOnlyTracks,
      properties: const {
        'video-format': 'h264',
        'container-fps': '30',
        'audio-codec-name': 'mp3',
      },
    );
    await _openMediaInfo(tester);
    expect(find.text(_l10n.mediaInfoVideoCodec), findsNothing);
    expect(find.text(_l10n.mediaInfoFrameRate), findsNothing);
    expect(_value(tester, _l10n.mediaInfoAudioCodec), 'mp3');
    expect(tester.takeException(), isNull);
    report.pass('M16.2');
  });

  testWidgets(
    'M16.2 video rows are hidden when a video file has no video track',
    (tester) async {
      final player = HeadlessPlayerService();
      await _pumpScreen(
        tester,
        player,
        path: '/audit/clip.mkv',
        tracks: _audioOnlyTracks,
        properties: const {'video-format': 'h264', 'container-fps': '30'},
      );
      await _openMediaInfo(tester);
      expect(find.text(_l10n.mediaInfoVideoCodec), findsNothing);
      expect(find.text(_l10n.mediaInfoFrameRate), findsNothing);
      expect(tester.takeException(), isNull);
      report.pass('M16.2');
    },
  );

  testWidgets('M16.3 sample rate, bitrate and file size are formatted', (
    tester,
  ) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(
      tester,
      player,
      path: '/audit/clip.mkv',
      tracks: _videoTracks,
      properties: const {
        'audio-bitrate': '320000',
        'audio-params/samplerate': '48000',
        'file-size': '512000',
        'container-fps': '30',
      },
    );
    await _openMediaInfo(tester);
    expect(_value(tester, _l10n.mediaInfoBitrate), '320 kbps');
    expect(_value(tester, _l10n.mediaInfoSampleRate), '48 kHz');
    expect(_value(tester, _l10n.mediaInfoFileSize), '500.0 KB');
    expect(_value(tester, _l10n.mediaInfoFrameRate), '30');
    expect(tester.takeException(), isNull);
    report.pass('M16.3');
  });

  testWidgets('M16.3 bitrate falls back to the video bitrate', (tester) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(
      tester,
      player,
      path: '/audit/clip.mkv',
      tracks: _videoTracks,
      properties: const {
        'video-bitrate': '2500000',
        'audio-params/samplerate': '44100',
      },
    );
    await _openMediaInfo(tester);
    expect(_value(tester, _l10n.mediaInfoBitrate), '2500 kbps');
    expect(_value(tester, _l10n.mediaInfoSampleRate), '44.1 kHz');
    expect(tester.takeException(), isNull);
    report.pass('M16.3');
  });

  testWidgets('M16.4 a failing property read still opens the dialog', (
    tester,
  ) async {
    final player = _FailingReadPlayer({
      'audio-codec-name',
      'audio-bitrate',
      'video-bitrate',
      'file-size',
    });
    await _pumpScreen(
      tester,
      player,
      path: '/audit/clip.mkv',
      tracks: _videoTracks,
      properties: const {
        'video-format': 'h264',
        'audio-params/samplerate': '44100',
      },
    );
    await _openMediaInfo(tester);
    expect(_value(tester, _l10n.mediaInfoVideoCodec), 'h264');
    expect(_value(tester, _l10n.mediaInfoSampleRate), '44.1 kHz');
    expect(_value(tester, _l10n.mediaInfoAudioCodec), _l10n.mediaInfoUnknown);
    expect(_value(tester, _l10n.mediaInfoBitrate), _l10n.mediaInfoUnknown);
    expect(_value(tester, _l10n.mediaInfoFileSize), _l10n.mediaInfoUnknown);
    expect(tester.takeException(), isNull);
    report.pass('M16.4');
  });
}
