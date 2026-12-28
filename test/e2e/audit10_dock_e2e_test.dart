import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/chapter_info.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/playback/sleep_timer_controller.dart';
import 'package:dacx/screens/player/widgets/player_bottom_dock.dart';
import 'package:dacx/services/advanced_playback_controller.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/seek_slider.dart';

import '../support/audit10_report.dart';

final report = Audit10Report(
  'dock',
  expectedIds: const [
    'M11.1',
    'M11.2',
    'M17.1',
    'M17.2',
    'M17.3',
    'M17.4',
    'M17.5',
  ],
);

const _positionText = '00:33';
const _durationKey = ValueKey('seek-duration-label');
const _hoverChapterKey = ValueKey('seek-hover-chapter');

ValueKey<String> _tick(int i) => ValueKey('seek-chapter-tick-$i');

ThemeData _theme() {
  final scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    extensions: [
      WindowVisuals.fromScheme(scheme, blurEnabled: false, blurStrength: 0),
    ],
  );
}

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: _theme(),
  home: Scaffold(body: child),
);

/// A seek bar of a fixed 600 px width, so fractions map to exact pixels.
Widget _seek({
  required Duration duration,
  Duration position = Duration.zero,
  List<ChapterInfo> chapters = const [],
  List<SeekMarker> markers = const [],
  Duration? rangeStart,
  Duration? rangeEnd,
  ValueChanged<double>? onSeekEnd,
}) => _app(
  Padding(
    padding: const EdgeInsets.all(20),
    child: SizedBox(
      width: 600,
      child: SeekSliderWithHover(
        position: position,
        duration: duration,
        chapters: chapters,
        markerPositions: markers,
        rangeStart: rangeStart,
        rangeEnd: rangeEnd,
        onSeekStart: () {},
        onSeekChange: (_) {},
        onSeekEnd: onSeekEnd ?? (_) {},
      ),
    ),
  ),
);

ChapterInfo _chapter(int index, String title, int seconds) => ChapterInfo(
  index: index,
  title: title,
  time: Duration(seconds: seconds),
);

Future<void> _hover(
  TestGesture gesture,
  WidgetTester tester,
  Rect bar,
  double fraction,
) async {
  await gesture.moveTo(Offset(bar.left + bar.width * fraction, bar.center.dy));
  await tester.pump();
}

Future<PlayerController> _pumpDock(
  WidgetTester tester, {
  List<ChapterInfo> chapters = const [],
}) async {
  tester.view.physicalSize = const Size(1200, 700);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsService(prefs);
  final sleep = SleepTimerController();
  final advanced = AdvancedPlaybackController(
    settings: settings,
    player: HeadlessPlayerService(),
  );
  addTearDown(() {
    advanced.dispose();
    sleep.dispose();
  });
  final player = PlayerController()
    ..position = const Duration(seconds: 33)
    ..duration = const Duration(minutes: 1)
    ..chapters = chapters;
  await tester.pumpWidget(
    _app(
      PlayerBottomDock(
        sleepTimer: sleep,
        advancedPlayback: advanced,
        player: player,
        settings: settings,
        seekPreviewService: SeekPreviewService(),
        hasMedia: true,
        onSeekStart: () {},
        onSeekChange: (_) {},
        onSeekEnd: (_) {},
        onPlayPause: () {},
        onStop: () {},
        onOpenFile: () {},
        onOpenFolder: () {},
        onOpenUrl: () {},
        onReopenLast: () {},
        onVolumeChanged: (_) {},
        onLoopModeChanged: (_) {},
        onRecentFileSelected: (_) {},
        onClearRecentFiles: () {},
        onSettingsPressed: () {},
        onMoreActions: (_) {},
        onPrevious: () {},
        onNext: () {},
        onToggleQueue: () {},
        onToggleMute: () {},
        onCycleSpeed: () {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  return player;
}

Text _durationText(WidgetTester tester) => tester.widget<Text>(
  find.descendant(of: find.byKey(_durationKey), matching: find.byType(Text)),
);

bool _tabular(TextStyle? style) =>
    style?.fontFeatures?.any((f) => f.feature == 'tnum' && f.value == 1) ??
    false;

void main() {
  tearDownAll(report.write);

  testWidgets('M11.1 position and duration labels use tabular figures', (
    tester,
  ) async {
    await _pumpDock(tester);
    expect(
      _tabular(tester.widget<Text>(find.text(_positionText)).style),
      isTrue,
    );
    expect(_tabular(_durationText(tester).style), isTrue);
    expect(_durationText(tester).data, '01:00');
    report.pass('M11.1');
  });

  testWidgets('M11.2 tabular style keeps the bodySmall size and colour', (
    tester,
  ) async {
    await _pumpDock(tester);
    final base = Theme.of(tester.element(find.byType(PlayerBottomDock)))
        .textTheme
        .bodySmall!;
    final position = tester.widget<Text>(find.text(_positionText)).style!;
    final duration = _durationText(tester).style!;
    expect(position.fontSize, base.fontSize);
    expect(position.color, base.color);
    expect(duration.fontSize, base.fontSize);
    expect(duration.color, base.color);
    report.pass('M11.2');
  });

  testWidgets('M17.1 dock passes chapters and ticks sit at their fraction', (
    tester,
  ) async {
    await _pumpDock(
      tester,
      chapters: [_chapter(0, 'Intro', 0), _chapter(1, 'Middle', 30)],
    );
    expect(find.byKey(_tick(0)), findsOneWidget);
    expect(find.byKey(_tick(1)), findsNothing);
    final bar = tester.getRect(find.byType(SeekSliderWithHover));
    expect(
      tester.getCenter(find.byKey(_tick(0))).dx,
      closeTo(bar.left + bar.width * 0.5, 1.0),
    );
    report.pass('M17.1');
  });

  testWidgets('M17.1 ticks are placed at their fraction of the bar', (
    tester,
  ) async {
    await tester.pumpWidget(
      _seek(
        duration: const Duration(seconds: 60),
        chapters: [_chapter(0, 'A', 15), _chapter(1, 'B', 30)],
      ),
    );
    // The slider's track starts and ends 24 px inside the bar.
    final track = tester.getRect(find.byType(SeekSliderWithHover)).deflate(24);
    expect(
      tester.getCenter(find.byKey(_tick(0))).dx,
      closeTo(track.left + track.width * 0.25, 1.0),
    );
    expect(
      tester.getCenter(find.byKey(_tick(1))).dx,
      closeTo(track.left + track.width * 0.5, 1.0),
    );
    expect(find.byKey(_tick(2)), findsNothing);
    report.pass('M17.1');
  });

  testWidgets('M17.2 ticks are inside an IgnorePointer and do not block seek', (
    tester,
  ) async {
    var seekEnds = 0;
    await tester.pumpWidget(
      _seek(
        duration: const Duration(seconds: 60),
        chapters: [_chapter(0, 'Middle', 30)],
        onSeekEnd: (_) => seekEnds++,
      ),
    );
    final ignore = tester
        .element(find.byKey(_tick(0)))
        .findAncestorWidgetOfExactType<IgnorePointer>();
    expect(ignore, isNotNull);
    expect(ignore!.ignoring, isTrue);

    await tester.tapAt(tester.getCenter(find.byKey(_tick(0))));
    await tester.pump();
    expect(seekEnds, 1);
    report.pass('M17.2');
  });

  testWidgets('M17.3 hover label shows the chapter under the pointer', (
    tester,
  ) async {
    await tester.pumpWidget(
      _seek(
        duration: const Duration(seconds: 60),
        chapters: [
          _chapter(0, 'Intro', 0),
          _chapter(1, 'Middle', 30),
          _chapter(2, '', 45),
        ],
      ),
    );
    final bar = tester.getRect(find.byType(SeekSliderWithHover));
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);

    await _hover(gesture, tester, bar, 0.1);
    expect(tester.widget<Text>(find.byKey(_hoverChapterKey)).data, 'Intro');

    await _hover(gesture, tester, bar, 0.49);
    expect(tester.widget<Text>(find.byKey(_hoverChapterKey)).data, 'Intro');

    await _hover(gesture, tester, bar, 0.5);
    expect(tester.widget<Text>(find.byKey(_hoverChapterKey)).data, 'Middle');

    await _hover(gesture, tester, bar, 0.8);
    expect(find.byKey(_hoverChapterKey), findsNothing);
    expect(tester.takeException(), isNull);
    report.pass('M17.3');
  });

  testWidgets('M17.3 no chapter text without chapters', (tester) async {
    await tester.pumpWidget(_seek(duration: const Duration(seconds: 60)));
    final bar = tester.getRect(find.byType(SeekSliderWithHover));
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await _hover(gesture, tester, bar, 0.5);
    expect(find.byKey(_hoverChapterKey), findsNothing);
    expect(find.text('00:30'), findsOneWidget);
    report.pass('M17.3');
  });

  testWidgets('M17.4 zero duration and many chapters do not throw', (
    tester,
  ) async {
    await tester.pumpWidget(
      _seek(duration: Duration.zero, chapters: [_chapter(0, 'Only', 30)]),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(_tick(0)), findsNothing);

    final many = [for (var i = 0; i < 250; i++) _chapter(i, 'C$i', i + 1)];
    await tester.pumpWidget(
      _seek(duration: const Duration(seconds: 1000), chapters: many),
    );
    final bar = tester.getRect(find.byType(SeekSliderWithHover));
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await _hover(gesture, tester, bar, 0.3);
    expect(tester.takeException(), isNull);
    expect(find.byKey(_tick(199)), findsOneWidget);
    expect(find.byKey(_tick(200)), findsNothing);
    report.pass('M17.4');
  });

  testWidgets('M17.5 markers and the A-B range keep their geometry', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _seek(
        duration: const Duration(seconds: 60),
        chapters: [_chapter(0, 'Chapter', 50)],
        markers: const [
          SeekMarker(position: Duration(seconds: 30), label: 'Intro'),
        ],
        rangeStart: const Duration(seconds: 15),
        rangeEnd: const Duration(seconds: 45),
      ),
    );
    final l10n = AppLocalizations.of(
      tester.element(find.byType(SeekSliderWithHover)),
    );
    // The slider's track starts and ends 24 px inside the bar.
    final track = tester.getRect(find.byType(SeekSliderWithHover)).deflate(24);

    final marker = tester.getRect(
      find.bySemanticsLabel(l10n.seekMarkerSemantics('Intro')),
    );
    expect(marker.center.dx, closeTo(track.left + track.width * 0.5, 1.0));
    expect(marker.height, 12);

    final range = tester.getRect(
      find.bySemanticsLabel(
        l10n.seekLoopRangeSemantics(
          PlayerController.formatDuration(const Duration(seconds: 15)),
          PlayerController.formatDuration(const Duration(seconds: 45)),
        ),
      ),
    );
    expect(range.left, closeTo(track.left + track.width * 0.25, 1.0));
    expect(range.right, closeTo(track.left + track.width * 0.75, 1.0));
    expect(range.height, 4);
    handle.dispose();
    report.pass('M17.5');
  });
}
