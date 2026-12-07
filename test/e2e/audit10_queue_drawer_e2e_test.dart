import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/player/widgets/play_queue_drawer.dart';
import 'package:dacx/screens/player/widgets/player_empty_state.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/queue_item_tile.dart';

import '../support/audit10_report.dart';

final report = Audit10Report(
  'queue-drawer',
  expectedIds: [
    'M6.1',
    'M6.2',
    'M6.3',
    'M13.1',
    'M13.2',
    'M13.3',
    'M14.1',
    'M14.2',
    'M14.3',
    'M14.4',
  ],
);

const _outline = ValueKey('queue-item-outline');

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

QueueItemTile _tile({
  required String name,
  bool isCurrent = false,
  bool isUrl = false,
  FocusNode? focusNode,
  String? reorderLabel,
  VoidCallback? onActivate,
  VoidCallback? onRemove,
}) {
  return QueueItemTile(
    focusNode: focusNode,
    name: name,
    isCurrent: isCurrent,
    isUrl: isUrl,
    playLabel: 'Play',
    removeLabel: 'Remove',
    reorderLabel: reorderLabel,
    colorScheme: _scheme,
    onActivate: onActivate ?? () {},
    onRemove: onRemove ?? () {},
  );
}

Finder _outlineIn(Finder tile) =>
    find.descendant(of: tile, matching: find.byKey(_outline));

BoxBorder? _outlineBorder(WidgetTester tester, Finder tile) {
  final box = tester.widget<Container>(_outlineIn(tile));
  return (box.foregroundDecoration as BoxDecoration?)?.border;
}

Set<IconData?> _iconsIn(WidgetTester tester, Finder scope) {
  return tester
      .widgetList<Icon>(find.descendant(of: scope, matching: find.byType(Icon)))
      .map((icon) => icon.icon)
      .toSet();
}

PlayQueueDrawer _drawer(PlaylistService playlist) => PlayQueueDrawer(
  playlist: playlist,
  hasCurrentFile: () => playlist.current != null,
  onShowMediaInfo: () {},
  onSetShuffle: (_) {},
  onClearQueue: () {},
  onActivateItem: (_) async => true,
  onRemoveItem: (_) {},
  onAddFiles: () {},
  onAddFolder: (_) {},
  onOpenPlaylist: (_) {},
  onSavePlaylist: () {},
  onRemoveMissing: () {},
);

Future<void> _openDrawer(WidgetTester tester, PlaylistService playlist) async {
  _setWindow(tester, const Size(800, 600));
  final scaffoldKey = GlobalKey<ScaffoldState>();
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        colorScheme: _scheme,
        useMaterial3: true,
        extensions: [
          WindowVisuals.fromScheme(
            _scheme,
            blurEnabled: false,
            blurStrength: 0,
          ),
        ],
      ),
      home: Scaffold(
        key: scaffoldKey,
        drawer: _drawer(playlist),
        body: const SizedBox.shrink(),
      ),
    ),
  );
  scaffoldKey.currentState!.openDrawer();
  await tester.pumpAndSettle();
}

class _UnsetIndexPlaylist extends PlaylistService {
  @override
  int get index => -1;
}

List<PlayableSource> _tracks(int count) => [
  for (var i = 0; i < count; i++) PlayableSource.file('/music/track$i.mp3'),
];

Widget _empty(List<String> recent) => PlayerEmptyState(
  tipDismissed: true,
  onDismissTip: () {},
  onOpenFile: () {},
  onOpenFolder: () {},
  onOpenPlaylist: () {},
  onOpenUrl: () {},
  onReopenLast: () {},
  recentFiles: recent,
  onOpenRecent: (_) {},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  group('Finding 6: queue row focus', () {
    testWidgets('M6.1 outline shows only while the row has focus', (
      tester,
    ) async {
      final first = FocusNode();
      final second = FocusNode();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final firstTile = find.byWidgetPredicate(
        (w) => w is QueueItemTile && w.name == 'Track 1',
      );
      final secondTile = find.byWidgetPredicate(
        (w) => w is QueueItemTile && w.name == 'Track 2',
      );
      await tester.pumpWidget(
        _app(
          FocusTraversalGroup(
            child: Column(
              children: [
                _tile(name: 'Track 1', focusNode: first),
                _tile(name: 'Track 2', focusNode: second),
              ],
            ),
          ),
        ),
      );
      expect(_outlineBorder(tester, firstTile), isNull);
      expect(_outlineBorder(tester, secondTile), isNull);

      first.requestFocus();
      await tester.pump();
      final border = _outlineBorder(tester, firstTile) as Border?;
      expect(border, isNotNull);
      expect(border!.top.width, 2);
      expect(border.top.color, _scheme.primary);
      expect(_outlineBorder(tester, secondTile), isNull);

      second.requestFocus();
      await tester.pumpAndSettle();
      expect(_outlineBorder(tester, firstTile), isNull);
      expect(_outlineBorder(tester, secondTile), isNotNull);
      report.pass('M6.1');
    });

    testWidgets('M6.2 focused current row keeps its fill and outline', (
      tester,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      final tile = find.byType(QueueItemTile);
      await tester.pumpWidget(
        _app(_tile(name: 'Track 1', isCurrent: true, focusNode: node)),
      );
      node.requestFocus();
      await tester.pump();

      final fill = tester.widget<Material>(
        find.descendant(of: tile, matching: find.byType(Material)).first,
      );
      expect(fill.color, _scheme.primaryContainer.withValues(alpha: 0.58));
      expect(_outlineBorder(tester, tile), isNotNull);
      report.pass('M6.2');
    });

    testWidgets('M6.3 keys and row label are unchanged', (tester) async {
      var activate = 0;
      var remove = 0;
      final first = FocusNode();
      final second = FocusNode();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await tester.pumpWidget(
        _app(
          FocusTraversalGroup(
            child: Column(
              children: [
                _tile(
                  name: 'Track 1',
                  focusNode: first,
                  onActivate: () => activate++,
                  onRemove: () => remove++,
                ),
                _tile(
                  name: 'Track 2',
                  isCurrent: true,
                  focusNode: second,
                  reorderLabel: 'Reorder',
                ),
              ],
            ),
          ),
        ),
      );

      first.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(second.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(first.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(activate, 2);
      expect(remove, 1);

      final label = tester.getSemantics(find.byType(QueueItemTile).at(1)).label;
      expect(label, 'Play: Track 2. Reorder');
      report.pass('M6.3');
    });
  });

  group('Finding 13: icons and labels', () {
    testWidgets('M13.1 row icons follow kind and current state', (
      tester,
    ) async {
      final playlist = PlaylistService()
        ..replaceSources([
          PlayableSource.file('/videos/clip.mkv'),
          PlayableSource.file('/music/song.mp3'),
          PlayableSource.url('https://cdn.example.com/stream.mp3'),
          PlayableSource.file('/videos/now.mp4'),
        ], startIndex: 3);
      addTearDown(playlist.dispose);
      await _openDrawer(tester, playlist);

      Finder row(String key) => find.byKey(ValueKey(key));

      final video = _iconsIn(tester, row('queue-0-/videos/clip.mkv'));
      expect(video, contains(Icons.movie));
      expect(video, isNot(contains(Icons.music_note)));

      final audio = _iconsIn(tester, row('queue-1-/music/song.mp3'));
      expect(audio, contains(Icons.music_note));
      expect(audio, isNot(contains(Icons.movie)));

      final url = _iconsIn(
        tester,
        row('queue-2-https://cdn.example.com/stream.mp3'),
      );
      expect(url, contains(Icons.link));

      final current = _iconsIn(tester, row('queue-3-/videos/now.mp4'));
      expect(current, contains(Icons.play_arrow));
      expect(current, isNot(contains(Icons.movie)));
      report.pass('M13.1');
    });

    testWidgets('M13.2 empty-state recents use displayName and icon by kind', (
      tester,
    ) async {
      _setWindow(tester, const Size(800, 900));
      await tester.pumpWidget(
        _app(_empty(['/music/album/track.mp3', '/videos/clip.mkv'])),
      );
      await tester.pumpAndSettle();

      final audioRow = find.byKey(const Key('empty-recent-0'));
      expect(
        find.descendant(
          of: audioRow,
          matching: find.text(
            PlayableSource.file('/music/album/track.mp3').displayName,
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: audioRow, matching: find.byIcon(Icons.music_note)),
        findsOneWidget,
      );

      final videoRow = find.byKey(const Key('empty-recent-1'));
      expect(
        find.descendant(of: videoRow, matching: find.text('clip.mkv')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: videoRow, matching: find.byIcon(Icons.movie)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: videoRow, matching: find.byIcon(Icons.music_note)),
        findsNothing,
      );
      report.pass('M13.2');
    });

    testWidgets('M13.3 recent tooltip keeps the full path', (tester) async {
      _setWindow(tester, const Size(800, 900));
      await tester.pumpWidget(
        _app(_empty(['/music/album/track.mp3', '/videos/clip.mkv'])),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('/music/album/track.mp3'), findsOneWidget);
      expect(find.byTooltip('/videos/clip.mkv'), findsOneWidget);
      report.pass('M13.3');
    });
  });

  group('Finding 14: queue header and reveal', () {
    testWidgets('M14.1 one item shows the singular count', (tester) async {
      final playlist = PlaylistService()..replaceSources(_tracks(1));
      addTearDown(playlist.dispose);
      await _openDrawer(tester, playlist);
      expect(find.text('1 item'), findsOneWidget);
      report.pass('M14.1');
    });

    testWidgets('M14.1 several items show the plural count', (tester) async {
      final playlist = PlaylistService()..replaceSources(_tracks(3));
      addTearDown(playlist.dispose);
      await _openDrawer(tester, playlist);
      expect(find.text('3 items'), findsOneWidget);
      report.pass('M14.1');
    });

    testWidgets('M14.1 an empty queue shows no count', (tester) async {
      final playlist = PlaylistService();
      addTearDown(playlist.dispose);
      await _openDrawer(tester, playlist);
      expect(find.textContaining('item'), findsNothing);
      expect(find.text('0 items'), findsNothing);
      report.pass('M14.1');
    });

    testWidgets('M14.2 opening reveals a current item far down the queue', (
      tester,
    ) async {
      final playlist = PlaylistService()
        ..replaceSources(_tracks(60), startIndex: 50);
      addTearDown(playlist.dispose);
      await _openDrawer(tester, playlist);

      final list = tester.getRect(find.byType(ReorderableListView));
      final row = tester.getRect(
        find.byKey(const ValueKey('queue-50-/music/track50.mp3')),
      );
      expect(row.top, greaterThanOrEqualTo(list.top));
      expect(row.bottom, lessThanOrEqualTo(list.bottom));
      expect(tester.takeException(), isNull);
      report.pass('M14.2');
    });

    testWidgets('M14.3 the list does not jump again while open', (
      tester,
    ) async {
      final playlist = PlaylistService()
        ..replaceSources(_tracks(60), startIndex: 50);
      addTearDown(playlist.dispose);
      await _openDrawer(tester, playlist);

      final scrollable = find
          .descendant(
            of: find.byType(ReorderableListView),
            matching: find.byType(Scrollable),
          )
          .first;
      double offset() =>
          tester.state<ScrollableState>(scrollable).position.pixels;

      expect(offset(), greaterThan(0));
      await tester.drag(
        find.byType(ReorderableListView),
        const Offset(0, 4000),
      );
      await tester.pumpAndSettle();
      expect(offset(), 0);

      playlist.moveItem(0, 5);
      await tester.pumpAndSettle();
      expect(offset(), 0);

      playlist.replaceSources(_tracks(60), startIndex: 50);
      await tester.pumpAndSettle();
      expect(offset(), 0);
      report.pass('M14.3');
    });

    testWidgets('M14.4 an empty queue opens without error', (tester) async {
      final playlist = PlaylistService();
      addTearDown(playlist.dispose);
      await _openDrawer(tester, playlist);
      expect(tester.takeException(), isNull);
      report.pass('M14.4');
    });

    testWidgets('M14.4 an unset index with items does not throw', (
      tester,
    ) async {
      // PlaylistService never keeps items with index -1, so force it.
      final playlist = _UnsetIndexPlaylist()..replaceSources(_tracks(4));
      addTearDown(playlist.dispose);
      expect(playlist.index, -1);
      await _openDrawer(tester, playlist);
      expect(tester.takeException(), isNull);
      expect(find.text('4 items'), findsOneWidget);
      report.pass('M14.4');
    });
  });
}
