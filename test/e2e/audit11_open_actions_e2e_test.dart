import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/screens/player/widgets/player_empty_state.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/transport_controls.dart';

import '../support/audit11_report.dart';

final report = Audit11Report(
  'open-actions',
  expectedIds: ['M4.1', 'M4.2', 'M4.3', 'M4.4', 'M5.1', 'M5.2', 'M5.3', 'M5.4'],
);

const _audio = '/music/album/track.mp3';
const _url = 'https://cdn.example.com/live/stream.mp3';

const _fileKey = Key('open-file-transport-button');
const _folderKey = Key('open-folder-transport-button');
const _urlKey = Key('open-url-transport-button');
const _reopenKey = Key('reopen-last-transport-button');
const _compactKey = Key('transport-compact-overflow');
const _emptyFileKey = Key('open-file-empty-button');
const _emptyFolderKey = Key('open-folder-empty-button');

Finder get _caret => find.byTooltip('Recent files');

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

TransportControls _bar({
  List<String> recents = const [],
  ValueChanged<String>? onRecent,
}) => TransportControls(
  isPlaying: false,
  volume: 50,
  hasMedia: false,
  speed: 1.0,
  loopMode: LoopMode.none,
  recentFiles: recents,
  onPlayPause: () {},
  onStop: () {},
  onOpenFile: () {},
  onOpenFolder: () {},
  onOpenUrl: () {},
  onReopenLast: () {},
  onVolumeChanged: (_) {},
  onLoopModeChanged: (_) {},
  onRecentFileSelected: onRecent ?? (_) {},
  onSettingsPressed: () {},
);

PlayerEmptyState _empty() => PlayerEmptyState(
  tipDismissed: false,
  onDismissTip: () {},
  onOpenFile: () {},
  onOpenFolder: () {},
  onOpenPlaylist: () {},
  onOpenUrl: () {},
  onReopenLast: () {},
);

Future<void> _pump(WidgetTester tester, double width, Widget body) async {
  _setWindow(tester, Size(width, 800));
  await tester.pumpWidget(_app(body));
  await tester.pumpAndSettle();
}

/// Bar at the bottom of a window, with an empty area above it for the menu.
Future<void> _pumpBottom(
  WidgetTester tester,
  Size size,
  List<String> recents, {
  ValueChanged<String>? onRecent,
}) async {
  _setWindow(tester, size);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
  await tester.pumpWidget(
    _app(
      Column(
        children: [
          const Expanded(child: SizedBox()),
          _bar(recents: recents, onRecent: onRecent),
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(_caret);
  await tester.pumpAndSettle();
}

Finder _iconIn(Key key, IconData icon) =>
    find.descendant(of: find.byKey(key), matching: find.byIcon(icon));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  testWidgets('M4.1 Open File shows the file icon in every surface', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar());
    expect(find.byKey(_fileKey), findsOneWidget, reason: 'full bar');
    expect(
      _iconIn(_fileKey, Icons.file_open_outlined),
      findsOneWidget,
      reason: 'full bar',
    );

    await _pump(tester, 600, _bar());
    expect(find.byKey(_fileKey), findsOneWidget, reason: 'compact bar');
    expect(
      _iconIn(_fileKey, Icons.file_open_outlined),
      findsOneWidget,
      reason: 'compact bar',
    );

    await _pump(tester, 800, _empty());
    expect(
      _iconIn(_emptyFileKey, Icons.file_open_outlined),
      findsOneWidget,
      reason: 'empty state',
    );
    report.pass('M4.1');
  });

  testWidgets('M4.2 Open Folder shows the folder icon in every surface', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar());
    expect(
      _iconIn(_folderKey, Icons.folder_open),
      findsOneWidget,
      reason: 'full bar',
    );

    await _pump(tester, 600, _bar());
    await tester.tap(find.byKey(_compactKey));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(PopupMenuItem<VoidCallback>),
        matching: find.byIcon(Icons.folder_open),
      ),
      findsOneWidget,
      reason: 'compact overflow',
    );

    await _pump(tester, 800, _empty());
    expect(
      _iconIn(_emptyFolderKey, Icons.folder_open),
      findsOneWidget,
      reason: 'empty state',
    );
    report.pass('M4.2');
  });

  test('M4.3 create_new_folder is not used under lib', () {
    final hits = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('Icons.create_new_folder')) {
          hits.add('${entity.path}:${i + 1}');
        }
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
    report.pass('M4.3');
  });

  testWidgets('M4.4 left-cluster actions each show a distinct icon', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar(recents: const [_audio]));
    final icons = <IconData>[];
    for (final key in const [_fileKey, _folderKey, _urlKey, _reopenKey]) {
      final icon = tester.widget<Icon>(
        find.descendant(of: find.byKey(key), matching: find.byType(Icon)),
      );
      icons.add(icon.icon!);
    }
    expect(icons.toSet(), hasLength(4), reason: '$icons');
    report.pass('M4.4');
  });

  testWidgets('M5.1 menu items end at or above the caret top', (tester) async {
    for (final count in const [1, 4, 10]) {
      final recents = [
        for (var i = 0; i < count; i++) '/music/album/track$i.mp3',
      ];
      await _pumpBottom(tester, const Size(1000, 800), recents);
      await _openMenu(tester);
      final caretTop = tester.getRect(_caret).top;
      for (final path in recents) {
        final item = tester.getRect(find.byKey(ValueKey<String>(path)));
        expect(
          item.bottom,
          lessThanOrEqualTo(caretTop + 0.5),
          reason: '$count recents, $path',
        );
      }
    }
    report.pass('M5.1');
  });

  testWidgets('M5.2 menu left edge lines up with the caret', (tester) async {
    await _pumpBottom(tester, const Size(1000, 800), const [_audio, _url]);
    await _openMenu(tester);
    final caret = tester.getRect(_caret);
    final item = tester.getRect(find.byKey(const ValueKey<String>(_audio)));
    expect((item.left - caret.left).abs(), lessThanOrEqualTo(8));
    report.pass('M5.2');
  });

  testWidgets('M5.3 a short window keeps the first items on screen', (
    tester,
  ) async {
    final many = [for (var i = 0; i < 10; i++) '/music/album/track$i.mp3'];
    await _pumpBottom(tester, const Size(1000, 300), many);
    await _openMenu(tester);
    expect(tester.takeException(), isNull);
    for (final path in many.take(2)) {
      final item = tester.getRect(find.byKey(ValueKey<String>(path)));
      expect(item.top, greaterThanOrEqualTo(0), reason: path);
      expect(item.bottom, lessThanOrEqualTo(300), reason: path);
    }
    report.pass('M5.3');
  });

  testWidgets('M5.4 selecting a bottom-bar item passes the exact string', (
    tester,
  ) async {
    const padded = ' /music/padded/track.mp3 ';
    final log = <String>[];
    await _pumpBottom(tester, const Size(1000, 800), const [
      _audio,
      padded,
      _url,
    ], onRecent: log.add);
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey<String>(padded)));
    await tester.pumpAndSettle();
    expect(log, [padded]);
    report.pass('M5.4');
  });
}
