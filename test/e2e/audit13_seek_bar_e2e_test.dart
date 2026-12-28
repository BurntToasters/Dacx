import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/l10n/app_localizations_en.dart';
import 'package:dacx/models/chapter_info.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/seek_slider.dart';

import '../support/audit13_report.dart';

final report = Audit13Report(
  'seek-bar',
  expectedIds: const ['M3.1', 'M3.2', 'M3.3', 'M3.4', 'M3.5', 'M3.6'],
);

final _l10n = AppLocalizationsEn();
const _duration = Duration(hours: 2);
const _widths = [400.0, 800.0, 1500.0];

class _RecordingPreview extends SeekPreviewService {
  Duration? target;

  @override
  Future<Uint8List?> requestPreview(Duration target) async {
    this.target = target;
    return null;
  }
}

class _Rig {
  _Rig(this.tester, this.mouse, this.seeks, this.preview);

  final WidgetTester tester;
  final TestGesture mouse;
  final List<Duration> seeks;
  final _RecordingPreview preview;

  Rect get bar => tester.getRect(find.byType(SeekSliderWithHover));

  /// Time that one pixel of the track stands for, plus the second that the
  /// label drops.
  Duration get tolerance =>
      _duration * (1.0 / (bar.width - 48)) + const Duration(seconds: 1);

  Future<Duration> hover(double x) async {
    await mouse.moveTo(Offset(bar.left + x, bar.center.dy));
    await tester.pump();
    final label = tester.widget<Text>(
      find.descendant(
        of: find.byType(SeekSliderWithHover),
        matching: find.byWidgetPredicate(
          (w) => w is Text && RegExp(r'^[\d:]+$').hasMatch(w.data ?? ''),
        ),
      ),
    );
    final parts = label.data!.split(':').map(int.parse).toList();
    return Duration(seconds: parts.fold(0, (total, part) => total * 60 + part));
  }

  Future<Duration> click(double x) async {
    seeks.clear();
    await tester.tapAt(Offset(bar.left + x, bar.center.dy));
    await tester.pumpAndSettle();
    return seeks.single;
  }
}

Future<TestGesture> _addMouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  return mouse;
}

Future<_Rig> _pump(
  WidgetTester tester,
  TestGesture mouse,
  double width, {
  List<ChapterInfo> chapters = const [],
  List<SeekMarker> markers = const [],
  Duration? rangeStart,
  Duration? rangeEnd,
}) async {
  tester.view.physicalSize = const Size(1600, 400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final seeks = <Duration>[];
  final preview = _RecordingPreview();
  final scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        colorScheme: scheme,
        extensions: [
          WindowVisuals.fromScheme(scheme, blurEnabled: false, blurStrength: 0),
        ],
      ),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: SeekSliderWithHover(
              position: Duration.zero,
              duration: _duration,
              chapters: chapters,
              markerPositions: markers,
              rangeStart: rangeStart,
              rangeEnd: rangeEnd,
              previewService: preview,
              previewEnabled: true,
              onSeekStart: () {},
              onSeekChange: (_) {},
              onSeekEnd: (ms) => seeks.add(Duration(milliseconds: ms.round())),
            ),
          ),
        ),
      ),
    ),
  );
  return _Rig(tester, mouse, seeks, preview);
}

Finder _labelled(String label) => find.byWidgetPredicate(
  (w) => w is Semantics && w.properties.label == label,
);

Matcher _near(Duration expected, Duration tolerance) => predicate<Duration>(
  (actual) => (actual - expected).abs() <= tolerance,
  'within $tolerance of $expected',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  testWidgets('M3.1 a click seeks to the time shown under the pointer', (
    tester,
  ) async {
    final mouse = await _addMouse(tester);
    for (final width in _widths) {
      final rig = await _pump(tester, mouse, width);
      for (final fraction in [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]) {
        final x = 24 + fraction * (width - 48);
        final shown = await rig.hover(x);
        final landed = await rig.click(x);
        expect(
          landed,
          _near(shown, const Duration(seconds: 1)),
          reason: 'bar $width px, x $x: shown $shown, landed $landed',
        );
      }
    }
    report.pass('M3.1');
  });

  testWidgets('M3.2 a click on a chapter tick lands on that chapter', (
    tester,
  ) async {
    const start = Duration(minutes: 12);
    final mouse = await _addMouse(tester);
    for (final width in _widths) {
      final rig = await _pump(
        tester,
        mouse,
        width,
        chapters: const [ChapterInfo(index: 0, title: 'Chapter', time: start)],
      );
      final tick = tester.getCenter(
        find.byKey(const ValueKey('seek-chapter-tick-0')),
      );
      expect(
        await rig.click(tick.dx - rig.bar.left),
        _near(start, rig.tolerance),
        reason: 'bar $width px',
      );
    }
    report.pass('M3.2');
  });

  testWidgets('M3.3 markers and the A-B range sit where they seek', (
    tester,
  ) async {
    const at = Duration(minutes: 100);
    const a = Duration(minutes: 10);
    const b = Duration(minutes: 90);
    final mouse = await _addMouse(tester);
    for (final width in _widths) {
      final rig = await _pump(
        tester,
        mouse,
        width,
        markers: const [SeekMarker(position: at, label: 'Mark')],
        rangeStart: a,
        rangeEnd: b,
      );
      final marker = tester.getCenter(
        _labelled(_l10n.seekMarkerSemantics('Mark')),
      );
      final range = tester.getRect(
        _labelled(_l10n.seekLoopRangeSemantics('10:00', '1:30:00')),
      );
      expect(
        await rig.click(marker.dx - rig.bar.left),
        _near(at, rig.tolerance),
      );
      expect(
        await rig.click(range.left - rig.bar.left),
        _near(a, rig.tolerance),
      );
      expect(
        await rig.click(range.right - rig.bar.left),
        _near(b, rig.tolerance),
      );
    }
    report.pass('M3.3');
  });

  testWidgets('M3.4 the preview picture is for the time shown', (tester) async {
    final mouse = await _addMouse(tester);
    for (final width in _widths) {
      final rig = await _pump(tester, mouse, width);
      final x = width * 0.3;
      final shown = await rig.hover(x);
      expect(rig.preview.target, _near(shown, const Duration(seconds: 1)));
      expect(await rig.click(x), _near(shown, const Duration(seconds: 1)));
    }
    report.pass('M3.4');
  });

  testWidgets('M3.5 both ends of the bar mean start and end', (tester) async {
    final mouse = await _addMouse(tester);
    for (final width in _widths) {
      final rig = await _pump(tester, mouse, width);
      expect(await rig.hover(3), Duration.zero);
      expect(await rig.click(3), Duration.zero);
      expect(await rig.hover(width - 3), _duration);
      expect(await rig.click(width - 3), _duration);
    }
    report.pass('M3.5');
  });

  testWidgets('M3.6 a very narrow bar does not throw', (tester) async {
    final rig = await _pump(
      tester,
      await _addMouse(tester),
      40,
      chapters: const [
        ChapterInfo(index: 0, title: 'Chapter', time: Duration(minutes: 12)),
      ],
      markers: const [SeekMarker(position: Duration(hours: 1), label: 'Mark')],
      rangeStart: const Duration(minutes: 10),
      rangeEnd: const Duration(minutes: 90),
    );
    await rig.mouse.moveTo(rig.bar.center);
    await tester.pump();
    expect(tester.takeException(), isNull);
    report.pass('M3.6');
  });
}
