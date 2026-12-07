import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/recent_entry_presentation.dart';
import 'package:dacx/screens/player/widgets/recent_files_list.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/widgets/recent_entry_icon.dart';
import 'package:dacx/widgets/transport_controls.dart';

import '../support/audit11_report.dart';

final report = Audit11Report(
  'dock',
  expectedIds: [for (var i = 1; i <= 12; i++) 'M2.$i'],
);

const _audio = '/music/album/track.mp3';
const _video = '/videos/clip.mkv';
const _url = 'https://cdn.example.com/live/stream.mp3';
const _three = [_audio, _video, _url];

const _reopenKey = Key('reopen-last-transport-button');
const _folderKey = Key('open-folder-transport-button');
const _urlKey = Key('open-url-transport-button');
const _compactKey = Key('transport-compact-overflow');

Finder get _caret => find.byTooltip('Recent files');

Widget _app(Widget body) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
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

Future<void> _pump(WidgetTester tester, double width, Widget bar) async {
  _setWindow(tester, Size(width, 800));
  await tester.pumpWidget(_app(bar));
  await tester.pumpAndSettle();
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(_caret);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  testWidgets('M2.1 caret sits directly right of Reopen Last and is slim', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar(recents: [_audio]));
    final reopen = tester.getRect(find.byKey(_reopenKey));
    final caret = tester.getRect(_caret);
    expect(caret.left - reopen.right, inInclusiveRange(0, 2));
    expect((caret.center.dy - reopen.center.dy).abs(), lessThan(1));
    expect(caret.width, lessThanOrEqualTo(28));
    report.pass('M2.1');
  });

  testWidgets('M2.2 caret shows only with recents, Reopen Last always', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar());
    expect(_caret, findsNothing);
    expect(find.byKey(_reopenKey), findsOneWidget);

    await _pump(tester, 1000, _bar(recents: [_audio]));
    expect(_caret, findsOneWidget);
    report.pass('M2.2');
  });

  testWidgets('M2.3 open buttons come in order before Reopen Last', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar(recents: [_audio]));
    final file = tester.getRect(
      find.byKey(const Key('open-file-transport-button')),
    );
    final folder = tester.getRect(find.byKey(_folderKey));
    final url = tester.getRect(find.byKey(_urlKey));
    final reopen = tester.getRect(find.byKey(_reopenKey));
    expect(file.left, lessThan(folder.left));
    expect(folder.left, lessThan(url.left));
    expect(url.left, lessThan(reopen.left));
    report.pass('M2.3');
  });

  testWidgets('M2.4 full-bar items show the icon for their kind only', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar(recents: _three));
    await _openMenu(tester);
    const expected = {
      _audio: Icons.music_note,
      _video: Icons.movie,
      _url: Icons.link,
    };
    for (final entry in expected.entries) {
      final item = find.byKey(ValueKey<String>(entry.key));
      for (final icon in expected.values) {
        expect(
          find.descendant(of: item, matching: find.byIcon(icon)),
          icon == entry.value ? findsOneWidget : findsNothing,
          reason: '${entry.key} with $icon',
        );
      }
    }
    report.pass('M2.4');
  });

  testWidgets('M2.5 full-bar titles use PlayableSource.displayName', (
    tester,
  ) async {
    await _pump(tester, 1000, _bar(recents: _three));
    await _openMenu(tester);
    for (final path in _three) {
      final title = PlayableSource.fromStored(path)!.displayName;
      expect(
        find.descendant(
          of: find.byKey(ValueKey<String>(path)),
          matching: find.text(title),
        ),
        findsOneWidget,
        reason: path,
      );
    }
    report.pass('M2.5');
  });

  testWidgets('M2.6 selecting a full-bar item passes the exact stored string', (
    tester,
  ) async {
    const padded = ' /music/padded/track.mp3 ';
    final log = <String>[];
    await _pump(
      tester,
      1000,
      _bar(recents: [padded, _audio], onRecent: log.add),
    );
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey<String>(padded)));
    await tester.pumpAndSettle();
    expect(log, [padded]);
    report.pass('M2.6');
  });

  testWidgets('M2.7 compact overflow recents keep icon, key and callback', (
    tester,
  ) async {
    final log = <String>[];
    await _pump(tester, 600, _bar(recents: _three, onRecent: log.add));
    await tester.tap(find.byKey(_compactKey));
    await tester.pumpAndSettle();
    for (final path in _three) {
      final item = find.byKey(ValueKey<String>('compact-recent-$path'));
      final icon = recentEntryIcon(
        RecentEntryPresentation.fromStored(path).kind,
      );
      expect(item, findsOneWidget, reason: path);
      expect(
        find.descendant(of: item, matching: find.byIcon(icon)),
        findsOneWidget,
        reason: path,
      );
    }
    await tester.tap(
      find.byKey(const ValueKey<String>('compact-recent-$_url')),
    );
    await tester.pumpAndSettle();
    expect(log, [_url]);
    report.pass('M2.7');
  });

  testWidgets('M2.8 at most ten recents are listed', (tester) async {
    final many = [for (var i = 0; i < 12; i++) '/music/album/track$i.mp3'];
    await _pump(tester, 1000, _bar(recents: many));
    await _openMenu(tester);
    for (var i = 0; i < 10; i++) {
      expect(
        find.byKey(ValueKey<String>(many[i])),
        findsOneWidget,
        reason: '$i',
      );
    }
    expect(find.byKey(ValueKey<String>(many[10])), findsNothing);
    expect(find.byKey(ValueKey<String>(many[11])), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await _pump(tester, 600, _bar(recents: many));
    await tester.tap(find.byKey(_compactKey));
    await tester.pumpAndSettle();
    expect(
      find.byKey(ValueKey<String>('compact-recent-${many[9]}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey<String>('compact-recent-${many[10]}')),
      findsNothing,
    );
    report.pass('M2.8');
  });

  testWidgets('M2.9 a very long title stays inside the menu', (tester) async {
    final long = '/music/${'verylong' * 40}.mp3';
    await _pump(tester, 1000, _bar(recents: [long]));
    await _openMenu(tester);
    expect(tester.takeException(), isNull);
    final item = tester.getRect(find.byKey(ValueKey<String>(long)));
    expect(item.left, greaterThanOrEqualTo(0));
    expect(item.right, lessThanOrEqualTo(1000));

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await _pump(tester, 600, _bar(recents: [long]));
    await tester.tap(find.byKey(_compactKey));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    report.pass('M2.9');
  });

  testWidgets('M2.10 recentEntryIcon matches the empty-state row icon', (
    tester,
  ) async {
    expect(recentEntryIcon(RecentEntryKind.audio), Icons.music_note);
    expect(recentEntryIcon(RecentEntryKind.video), Icons.movie);
    expect(recentEntryIcon(RecentEntryKind.url), Icons.link);

    _setWindow(tester, const Size(800, 900));
    await tester.pumpWidget(
      _app(const SizedBox(width: 400, child: RecentFilesList(recents: _three))),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < _three.length; i++) {
      final kind = RecentEntryPresentation.fromStored(_three[i]).kind;
      expect(
        find.descendant(
          of: find.byKey(Key('empty-recent-$i')),
          matching: find.byIcon(recentEntryIcon(kind)),
        ),
        findsOneWidget,
        reason: _three[i],
      );
    }
    report.pass('M2.10');
  });

  testWidgets(
    'M2.12 caret icon uses onSurfaceVariant and a rounded highlight',
    (tester) async {
      await _pump(tester, 1000, _bar(recents: [_audio]));
      final caret = find.byTooltip('Recent files');
      final colors = Theme.of(tester.element(caret)).colorScheme;
      final icon = tester.widget<Icon>(
        find.descendant(
          of: caret,
          matching: find.byIcon(Icons.arrow_drop_down),
        ),
      );
      expect(icon.color, colors.onSurfaceVariant);
      final button = tester.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      expect(button.borderRadius, BorderRadius.circular(14));
      report.pass('M2.12');
    },
  );

  testWidgets('M2.11 Reopen Last sits 8 px after Open URL', (tester) async {
    await _pump(tester, 1000, _bar(recents: [_audio]));
    final url = tester.getRect(find.byKey(_urlKey));
    final reopen = tester.getRect(find.byKey(_reopenKey));
    expect(reopen.left - url.right, closeTo(8, 0.01));
    report.pass('M2.11');
  });
}
