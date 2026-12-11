import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/recent_entry_presentation.dart';
import 'package:dacx/screens/player/widgets/player_center_panel.dart';
import 'package:dacx/screens/player/widgets/player_empty_state.dart';
import 'package:dacx/screens/player/widgets/recent_files_list.dart';
import 'package:dacx/theme/window_visuals.dart';

import '../support/audit11_report.dart';

final report = Audit11Report(
  'empty-state',
  expectedIds: [for (var i = 1; i <= 16; i++) 'M1.$i'],
);

const _mixed = [
  '/music/album/track.mp3',
  '/videos/clip.mkv',
  'https://cdn.example.com/live/stream.mp3',
];

final _longRecents = [
  '/${'deep' * 60}/${'name' * 60}.mp3',
  'https://${'host' * 30}.example.com/${'path' * 60}.mp4',
];

ColorScheme get _scheme => ColorScheme.fromSeed(seedColor: Colors.teal);

Widget _app(Widget body) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: ThemeData(
    colorScheme: _scheme,
    useMaterial3: true,
    extensions: [
      WindowVisuals.fromScheme(_scheme, blurEnabled: false, blurStrength: 0),
    ],
  ),
  home: Scaffold(body: body),
);

void _setWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _list(
  List<String> recents, {
  ValueChanged<String>? onOpen,
  double width = 400,
}) => Align(
  alignment: Alignment.topLeft,
  child: SizedBox(
    width: width,
    child: RecentFilesList(recents: recents, onOpen: onOpen),
  ),
);

PlayerEmptyState _empty({List<String> recent = const []}) => PlayerEmptyState(
  tipDismissed: false,
  onDismissTip: () {},
  onOpenFile: () {},
  onOpenFolder: () {},
  onOpenPlaylist: () {},
  onOpenUrl: () {},
  onReopenLast: () {},
  recentFiles: recent,
  onOpenRecent: (_) {},
);

Future<void> _pumpEmpty(
  WidgetTester tester,
  Size size, {
  List<String> recent = const [],
}) async {
  _setWindow(tester, size);
  await tester.pumpWidget(_app(_empty(recent: recent)));
  await tester.pumpAndSettle();
}

Finder _row(int i) => find.byKey(Key('empty-recent-$i'));

Finder _rowText(int i, String text) =>
    find.descendant(of: _row(i), matching: find.text(text));

Finder _rowIcon(int i, IconData icon) =>
    find.descendant(of: _row(i), matching: find.byIcon(icon));

/// Moves focus with Tab until the row at [rowKey] holds primary focus.
Future<void> _focusRow(WidgetTester tester, Finder row) async {
  final rowElement = tester.element(row);
  for (var i = 0; i < 40; i++) {
    final focused = FocusManager.instance.primaryFocus?.context;
    var inside = false;
    focused?.visitAncestorElements((element) {
      inside = element == rowElement;
      return !inside;
    });
    if (inside) return;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  fail('row never received keyboard focus');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  testWidgets('M1.1 rows share one left edge and one width', (tester) async {
    await _pumpEmpty(tester, const Size(800, 900), recent: _mixed);
    final first = tester.getRect(_row(0));
    for (var i = 1; i < _mixed.length; i++) {
      final rect = tester.getRect(_row(i));
      expect(rect.left, first.left, reason: 'row $i');
      expect(rect.width, first.width, reason: 'row $i');
    }
    expect(tester.takeException(), isNull);
    report.pass('M1.1');
  });

  testWidgets('M1.2 titles and tooltips use the stored string', (tester) async {
    await _pumpEmpty(tester, const Size(800, 900), recent: _mixed);
    const titles = ['track.mp3', 'clip.mkv', 'stream.mp3'];
    for (var i = 0; i < _mixed.length; i++) {
      expect(find.byTooltip(_mixed[i]), findsOneWidget, reason: 'tip $i');
      expect(_rowText(i, titles[i]), findsOneWidget, reason: 'title $i');
      expect(
        titles[i],
        PlayableSource.fromStored(_mixed[i])!.displayName,
        reason: 'title $i',
      );
    }
    report.pass('M1.2');
  });

  testWidgets('M1.3 file location is the parent folder name', (tester) async {
    final entry = RecentEntryPresentation.fromStored('/music/album/track.mp3');
    expect(entry.title, 'track.mp3');
    expect(entry.location, 'album');
    await _pumpEmpty(tester, const Size(800, 900), recent: _mixed);
    expect(_rowText(0, 'album'), findsOneWidget);
    report.pass('M1.3');
  });

  test('M1.4 a file directly in a root has no location', () {
    expect(RecentEntryPresentation.fromStored('/track.mp3').location, '');
    expect(RecentEntryPresentation.fromStored('track.mp3').location, '');
    report.pass('M1.4');
  });

  test('M1.5 a UNC path uses the Windows folder name', () {
    final entry = RecentEntryPresentation.fromStored(
      r'\\server\share\dir\file.mp3',
    );
    expect(entry.title, 'file.mp3');
    expect(entry.location, 'dir');
    expect(
      RecentEntryPresentation.fromStored(r'\\server\share\file.mp3').location,
      '',
    );
    report.pass('M1.5');
  });

  testWidgets('M1.6 a URL location is its host', (tester) async {
    final entry = RecentEntryPresentation.fromStored(
      'https://cdn.example.com/live/stream.mp3',
    );
    expect(entry.kind, RecentEntryKind.url);
    expect(entry.location, 'cdn.example.com');
    await _pumpEmpty(tester, const Size(800, 900), recent: _mixed);
    expect(_rowText(2, 'cdn.example.com'), findsOneWidget);
    report.pass('M1.6');
  });

  testWidgets('M1.7 icons follow the row kind', (tester) async {
    await _pumpEmpty(tester, const Size(800, 900), recent: _mixed);
    expect(_rowIcon(0, Icons.music_note), findsOneWidget);
    expect(_rowIcon(0, Icons.movie), findsNothing);
    expect(_rowIcon(1, Icons.movie), findsOneWidget);
    expect(_rowIcon(1, Icons.music_note), findsNothing);
    expect(_rowIcon(2, Icons.link), findsOneWidget);
    expect(_rowIcon(2, Icons.movie), findsNothing);
    report.pass('M1.7');
  });

  testWidgets('M1.8 Reopen Last sits in the Recent header', (tester) async {
    await _pumpEmpty(
      tester,
      const Size(800, 900),
      recent: _mixed.take(1).toList(),
    );
    final reopen = tester.getRect(
      find.byKey(const Key('reopen-last-empty-button')),
    );
    final openUrl = tester.getRect(
      find.byKey(const Key('open-url-empty-button')),
    );
    final label = tester.getRect(find.text('Recent'));
    expect(reopen.top, greaterThan(openUrl.bottom));
    expect(reopen.top, lessThan(label.bottom));
    expect(reopen.bottom, greaterThan(label.top));

    await _pumpEmpty(tester, const Size(800, 900));
    expect(find.byKey(const Key('reopen-last-empty-button')), findsNothing);
    report.pass('M1.8');
  });

  testWidgets('M1.9 narrow parents with long names never overflow', (
    tester,
  ) async {
    _setWindow(tester, const Size(800, 900));
    await tester.pumpWidget(_app(_list(_longRecents, width: 100)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_app(_list(_longRecents, width: 60)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    for (final size in const [Size(200, 200), Size(240, 400), Size(300, 600)]) {
      await _pumpEmpty(tester, size, recent: _longRecents);
      expect(tester.takeException(), isNull, reason: '$size');
    }
    report.pass('M1.9');
  });

  testWidgets('M1.10 tap passes the exact stored string', (tester) async {
    const padded = ' /music/padded/track.mp3 ';
    final log = <String>[];
    await tester.pumpWidget(_app(_list([..._mixed, padded], onOpen: log.add)));
    await tester.pumpAndSettle();
    await tester.tap(_row(3));
    await tester.pump();
    expect(log, [padded]);

    await tester.pumpWidget(_app(_list(_mixed)));
    await tester.pumpAndSettle();
    final inkWell = tester.widget<InkWell>(
      find.descendant(of: _row(0), matching: find.byType(InkWell)),
    );
    expect(inkWell.onTap, isNull);
    await tester.tap(_row(0));
    await tester.pump();
    expect(tester.takeException(), isNull);
    report.pass('M1.10');
  });

  testWidgets('M1.11 Enter and Space open a focused row once', (tester) async {
    final log = <String>[];
    await tester.pumpWidget(_app(_list(_mixed, onOpen: log.add)));
    await tester.pumpAndSettle();
    await _focusRow(tester, _row(1));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(log, [_mixed[1]]);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(log, [_mixed[1], _mixed[1]]);
    report.pass('M1.11');
  });

  testWidgets('M1.12 five rows, or three in the compact layout', (
    tester,
  ) async {
    final eight = [for (var i = 0; i < 8; i++) '/music/a$i/track$i.mp3'];
    await _pumpEmpty(tester, const Size(800, 900), recent: eight);
    for (var i = 0; i < 5; i++) {
      expect(_row(i), findsOneWidget, reason: 'normal row $i');
    }
    expect(_row(5), findsNothing, reason: 'normal');

    await _pumpEmpty(tester, const Size(480, 320), recent: eight);
    for (var i = 0; i < 3; i++) {
      expect(_row(i), findsOneWidget, reason: 'compact row $i');
    }
    for (var i = 3; i < 8; i++) {
      expect(_row(i), findsNothing, reason: 'compact row $i');
    }
    expect(tester.takeException(), isNull);
    report.pass('M1.12');
  });

  testWidgets('M1.13 hero icon shrinks only with recents', (tester) async {
    double hero() => tester
        .widget<PlayerCenterIconSurface>(find.byType(PlayerCenterIconSurface))
        .diameter;

    await _pumpEmpty(tester, const Size(800, 900));
    expect(hero(), 132);
    await _pumpEmpty(tester, const Size(800, 900), recent: _mixed);
    expect(hero(), 96);
    await _pumpEmpty(tester, const Size(800, 500));
    expect(hero(), 72);
    await _pumpEmpty(tester, const Size(800, 500), recent: _mixed);
    expect(hero(), 56);
    report.pass('M1.13');
  });

  test('M1.14 fromStored does not throw on empty or whitespace input', () {
    for (final stored in ['', '   ', '\t\n']) {
      late RecentEntryPresentation entry;
      expect(
        () => entry = RecentEntryPresentation.fromStored(stored),
        returnsNormally,
      );
      expect(entry.title, stored);
      expect(entry.location, '');
    }
    report.pass('M1.14');
  });

  test('M1.15 a URL with a video extension is classed as URL', () {
    final entry = RecentEntryPresentation.fromStored(
      'https://cdn.example.com/clip.mp4',
    );
    expect(entry.kind, RecentEntryKind.url);
    expect(
      RecentEntryPresentation.fromStored('/videos/clip.mp4').kind,
      RecentEntryKind.video,
    );
    report.pass('M1.15');
  });

  testWidgets('M1.16 row height follows the compact layout', (tester) async {
    await _pumpEmpty(tester, const Size(800, 500), recent: _mixed);
    for (var i = 0; i < _mixed.length; i++) {
      expect(tester.getRect(_row(i)).height, 32, reason: 'compact row $i');
    }

    await _pumpEmpty(tester, const Size(800, 900), recent: _mixed);
    for (var i = 0; i < _mixed.length; i++) {
      expect(tester.getRect(_row(i)).height, 36, reason: 'normal row $i');
    }
    expect(tester.takeException(), isNull);
    report.pass('M1.16');
  });
}
