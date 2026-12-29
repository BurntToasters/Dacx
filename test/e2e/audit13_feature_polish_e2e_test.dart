import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/l10n/app_localizations_en.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/sleep_timer_controller.dart';
import 'package:dacx/screens/settings_screen.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/widgets/equalizer_dialog.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'feature-polish',
  expectedIds: [for (var i = 1; i <= 12; i++) 'M46.$i'],
);

final AppLocalizations _l10n = AppLocalizationsEn();

const _tracks = Tracks(
  audio: [
    AudioTrack('auto', null, null),
    AudioTrack('no', null, null),
    AudioTrack('1', 'English', 'eng'),
    AudioTrack('2', 'German', 'ger'),
  ],
  subtitle: [
    SubtitleTrack('auto', null, null),
    SubtitleTrack('no', null, null),
    SubtitleTrack('1', 'Signs', 'eng'),
    SubtitleTrack('2', 'Full', 'ger'),
  ],
);

/// Answers `aid` and `sid` like mpv, while the track stream says "auto".
class _Player extends HeadlessPlayerService {
  String? aid;
  String? sid;
  bool failReads = false;
  Completer<void>? gate;

  @override
  Future<String?> getProperty(String name) async {
    if (name == 'aid' || name == 'sid') {
      await gate?.future;
      if (failReads) throw StateError('engine gone');
      return name == 'aid' ? aid : sid;
    }
    return super.getProperty(name);
  }

  @override
  Future<bool> setSubtitleTrack(SubtitleTrack track) async {
    final ok = await super.setSubtitleTrack(track);
    if (sid != null) sid = track.id;
    return ok;
  }

  List<String> get subtitles => [
    for (final track in subtitleTrackCalls) track.id,
  ];
}

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<(_Player, StreamController<MediaSessionCommand>)> _play(
  WidgetTester tester, {
  String? aid,
  String? sid,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = _Player()
    ..aid = aid
    ..sid = sid;
  final commands = StreamController<MediaSessionCommand>.broadcast();
  final first = PlayableSource.file('/audit/one.mkv');
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialLoadedSource: first,
      initialPlaylistSources: [first, PlayableSource.file('/audit/two.mkv')],
      mediaSessionCommandsForTesting: commands,
    ),
  );
  await _settle(tester);
  player.emitTracks(_tracks);
  await _settle(tester);
  return (player, commands);
}

Future<void> _close(
  WidgetTester tester,
  StreamController<MediaSessionCommand> commands,
) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 5));
  await commands.close();
}

Future<void> _openPicker(WidgetTester tester, String entry) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(_l10n.menuTracks));
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry));
  await _settle(tester);
}

/// Labels of the marked rows in the open picker.
List<String> _marked(WidgetTester tester) {
  return [
    for (final row
        in find
            .ancestor(
              of: find.byIcon(Icons.radio_button_checked),
              matching: find.byType(SimpleDialogOption),
            )
            .evaluate())
      tester
          .widget<Text>(
            find.descendant(
              of: find.byWidget(row.widget),
              matching: find.byType(Text),
            ),
          )
          .data!,
  ];
}

Future<void> _closePicker(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
  expect(find.byType(SimpleDialog), findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M46.1 the audio picker marks the track that plays', (
    tester,
  ) async {
    final (_, commands) = await _play(tester, aid: '2', sid: '1');
    await _openPicker(tester, _l10n.dialogAudioTrackTitle);
    expect(_marked(tester), [contains('German')]);
    await _closePicker(tester);
    report.pass('M46.1');
    await _close(tester, commands);
  });

  testWidgets('M46.2 the subtitle picker marks what is shown', (tester) async {
    final (player, commands) = await _play(tester, aid: '1', sid: '2');
    await _openPicker(tester, _l10n.dialogSubtitleTrackTitle);
    expect(_marked(tester), [contains('Full')]);
    await _closePicker(tester);
    player.sid = 'no';
    await _openPicker(tester, _l10n.dialogSubtitleTrackTitle);
    expect(_marked(tester), [_l10n.subtitleTrackOff]);
    await _closePicker(tester);
    report.pass('M46.2');
    await _close(tester, commands);
  });

  testWidgets('M46.3 the pickers open without an answer', (tester) async {
    final (player, commands) = await _play(tester);
    player.failReads = true;
    for (final entry in [
      _l10n.dialogAudioTrackTitle,
      _l10n.dialogSubtitleTrackTitle,
    ]) {
      await _openPicker(tester, entry);
      expect(find.byType(SimpleDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _closePicker(tester);
    }
    report.pass('M46.3');
    await _close(tester, commands);
  });

  testWidgets('M46.4 no picker opens for a file that is gone', (tester) async {
    final (player, commands) = await _play(tester, aid: '1', sid: '1');
    for (final entry in [
      _l10n.dialogAudioTrackTitle,
      _l10n.dialogSubtitleTrackTitle,
    ]) {
      final gate = player.gate = Completer<void>();
      await _openPicker(tester, entry);
      expect(find.byType(SimpleDialog), findsNothing);
      final opened = player.openCalls.length;
      commands.add(
        MediaSessionCommand(opened == 0 ? 'next' : 'previous', null),
      );
      await _settle(tester);
      expect(player.openCalls.length, opened + 1);
      gate.complete();
      player.gate = null;
      await _settle(tester);
      expect(find.byType(SimpleDialog), findsNothing);
      player.emitTracks(_tracks);
      await _settle(tester);
    }
    report.pass('M46.4');
    await _close(tester, commands);
  });

  testWidgets('M46.5 V hides subtitles that the engine turned on again', (
    tester,
  ) async {
    final (player, commands) = await _play(tester, aid: '1', sid: '1');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await _settle(tester);
    expect(player.subtitles, ['no']);

    commands.add(const MediaSessionCommand('next', null));
    await _settle(tester);
    expect(player.openCalls, hasLength(1));
    player
      ..sid = '1'
      ..emitTracks(_tracks)
      ..emitTrack(const Track());
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await _settle(tester);
    expect(player.subtitles, ['no', 'no']);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await _settle(tester);
    expect(player.subtitles, ['no', 'no', '1']);
    report.pass('M46.5');
    await _close(tester, commands);
  });

  test('M46.6 M46.7 the sleep timer ends after the computer slept', () {
    fakeAsync((async) {
      var slept = Duration.zero;
      var fired = 0;
      final timer = SleepTimerController(
        clock: () => DateTime(2026).add(async.elapsed + slept),
        onFire: () => fired++,
      );
      timer.startMinutes(30);
      async.elapse(const Duration(minutes: 10));
      expect(fired, 0);
      slept = const Duration(hours: 8);
      async.elapse(const Duration(seconds: 2));
      expect(fired, 1);
      expect(timer.isActive, isFalse);
      report.pass('M46.6');
      async.elapse(const Duration(hours: 1));
      expect(fired, 1);

      // Without sleep, clock and timer end in the same second.
      timer.startMinutes(15);
      async.elapse(const Duration(hours: 1));
      expect(fired, 2);
      report.pass('M46.7');
      timer.dispose();
    });
  });

  test('M46.8 the sleep timer ends although the clock went back', () {
    fakeAsync((async) {
      var shift = Duration.zero;
      var fired = 0;
      final timer = SleepTimerController(
        clock: () => DateTime(2026).add(async.elapsed + shift),
        onFire: () => fired++,
      );
      timer.startMinutes(15);
      async.elapse(const Duration(minutes: 5));
      shift = const Duration(hours: -3);
      async.elapse(const Duration(minutes: 10));
      expect(fired, 1);
      timer.dispose();
    });
    report.pass('M46.8');
  });

  testWidgets('M46.9 M46.10 the equalizer labels show half steps', (
    tester,
  ) async {
    for (final (size, scale) in [
      (const Size(900, 700), 1.0),
      (const Size(480, 320), 1.0),
      (const Size(480, 320), 2.0),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final services = await PlayerScreenHarness.createServices();
      services.settings.eqBands = [
        0.5,
        1,
        -11.5,
        -0.04,
        0,
        12,
        -12,
        3,
        -0.5,
        2,
      ];
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => unawaited(
                showEqualizerDialog(
                  context: context,
                  settings: services.settings,
                  onApply: () async {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      for (final text in ['0.5', '1', '-11.5', '12', '-12', '3', '-0.5', '2']) {
        expect(find.text(_l10n.eqGainDb(text)), findsOneWidget, reason: text);
      }
      expect(find.text(_l10n.eqGainDb('0')), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      final heights = {
        for (final text in ['0.5', '-11.5', '3'])
          tester.getRect(find.text(_l10n.eqGainDb(text))).height.round(),
      };
      expect(heights.reduce((a, b) => a > b ? a : b), lessThan(20 * scale));
    }
    report.pass('M46.9');
    report.pass('M46.10');
  });

  testWidgets('M46.11 M46.12 the licences page names mpv and FFmpeg once', (
    tester,
  ) async {
    PlayerScreenHarness.configureDesktopViewport(tester);
    final services = await PlayerScreenHarness.createServices();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SettingsScreen(
          settings: services.settings,
          debugLog: services.debugLog,
          updateService: services.updates,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.text(_l10n.settingsOpenSourceLicenses);
    await tester.scrollUntilVisible(
      tile,
      300,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(tile);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.byType(LicensePage), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(LicensePage), findsNothing);
    }
    final native = <LicenseEntry>[];
    await tester.runAsync(() async {
      await for (final entry in LicenseRegistry.licenses) {
        if (entry.packages.contains('mpv') ||
            entry.packages.contains('FFmpeg')) {
          native.add(entry);
        }
      }
    });
    final names = [for (final entry in native) ...entry.packages]..sort();
    expect(names, ['FFmpeg', 'mpv']);
    for (final entry in native) {
      final text = entry.paragraphs.map((p) => p.text).join('\n');
      expect(text, contains('Copyright'));
      expect(text, contains('GNU Lesser General Public License'));
    }
    report.pass('M46.11');
    report.pass('M46.12');
    await services.settings.flushPendingWrites();
  });
}
