import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:dacx/l10n/app_localizations_en.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/track_list_policy.dart';
import 'package:dacx/services/headless_player_service.dart';

import '../support/audit10_report.dart';
import '../support/player_screen_harness.dart';

final _l10n = AppLocalizationsEn();

final report = Audit10Report(
  'menu',
  expectedIds: const ['M5.1', 'M5.2', 'M5.3', 'M5.4'],
);

Future<void> _pumpScreen(
  WidgetTester tester,
  HeadlessPlayerService player,
) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialLoadedSource: PlayableSource.file('/audit/movie.mkv'),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pumpAndSettle();
  // Sanity check that the menu opened, so absence checks mean something.
  expect(find.text(_l10n.buttonOpenUrl), findsOneWidget);
}

Future<void> _openTracksSubmenu(WidgetTester tester) async {
  await tester.tap(find.text(_l10n.menuTracks));
  await tester.pumpAndSettle();
}

Tracks _tracks({
  List<AudioTrack> audio = const [],
  List<SubtitleTrack> subtitle = const [],
}) {
  return Tracks(
    audio: [AudioTrack.auto(), AudioTrack.no(), ...audio],
    video: const [],
    subtitle: [SubtitleTrack.auto(), SubtitleTrack.no(), ...subtitle],
  );
}

const _english = AudioTrack('1', 'English', null);
const _commentary = AudioTrack('2', 'Commentary', null);
const _subEnglish = SubtitleTrack('1', 'English', null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M5.1 one real audio track hides Audio track', (tester) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(tester, player);
    player.emitTracks(_tracks(audio: [_english]));
    await tester.pump();
    await tester.pump();

    await _openMore(tester);
    expect(find.text(_l10n.menuTracks), findsNothing);
    expect(find.text(_l10n.dialogAudioTrackTitle), findsNothing);
    expect(tester.takeException(), isNull);
    report.pass('M5.1');
  });

  testWidgets('M5.2 no real subtitle track hides Subtitle track', (
    tester,
  ) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(tester, player);
    player.emitTracks(_tracks(audio: [_english, _commentary]));
    await tester.pump();
    await tester.pump();

    await _openMore(tester);
    await _openTracksSubmenu(tester);
    expect(find.text(_l10n.dialogAudioTrackTitle), findsOneWidget);
    expect(find.text(_l10n.dialogSubtitleTrackTitle), findsNothing);
    expect(tester.takeException(), isNull);
    report.pass('M5.2');
  });

  testWidgets('M5.3 two real audio and one real subtitle show their entries', (
    tester,
  ) async {
    final player = HeadlessPlayerService();
    await _pumpScreen(tester, player);
    player.emitTracks(
      _tracks(audio: [_english, _commentary], subtitle: [_subEnglish]),
    );
    await tester.pump();
    await tester.pump();

    await _openMore(tester);
    await _openTracksSubmenu(tester);
    expect(find.text(_l10n.dialogAudioTrackTitle), findsOneWidget);
    expect(find.text(_l10n.dialogSubtitleTrackTitle), findsOneWidget);
    expect(tester.takeException(), isNull);
    report.pass('M5.3');
  });

  testWidgets(
    'M5.3 one real audio with one real subtitle shows only Subtitle',
    (tester) async {
      final player = HeadlessPlayerService();
      await _pumpScreen(tester, player);
      player.emitTracks(_tracks(audio: [_english], subtitle: [_subEnglish]));
      await tester.pump();
      await tester.pump();

      await _openMore(tester);
      await _openTracksSubmenu(tester);
      expect(find.text(_l10n.dialogAudioTrackTitle), findsNothing);
      expect(find.text(_l10n.dialogSubtitleTrackTitle), findsOneWidget);
      expect(tester.takeException(), isNull);
      report.pass('M5.3');
    },
  );

  testWidgets(
    'M5.4 null and empty tracks show neither entry without throwing',
    (tester) async {
      expect(TrackListPolicy.realAudioCount(null), 0);
      expect(TrackListPolicy.realSubtitleCount(null), 0);
      expect(TrackListPolicy.showAudioEntry(null), isFalse);
      expect(TrackListPolicy.showSubtitleEntry(null), isFalse);

      final player = HeadlessPlayerService();
      await _pumpScreen(tester, player);
      await _openMore(tester);
      expect(find.text(_l10n.menuTracks), findsNothing);
      expect(find.text(_l10n.dialogAudioTrackTitle), findsNothing);
      expect(find.text(_l10n.dialogSubtitleTrackTitle), findsNothing);
      expect(tester.takeException(), isNull);
      report.pass('M5.4');
    },
  );
}
