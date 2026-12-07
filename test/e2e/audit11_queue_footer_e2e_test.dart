import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/player/widgets/play_queue_drawer.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/theme/window_visuals.dart';

import '../support/audit11_report.dart';

final report = Audit11Report(
  'queue-footer',
  expectedIds: ['M3.1', 'M3.2', 'M3.3', 'M3.4', 'M3.5', 'M3.6'],
);

const _addFilesKey = Key('queue-add-files-button');
const _addFolderKey = Key('queue-add-folder-button');
const _openPlaylistKey = Key('queue-open-playlist-button');
const _savePlaylistKey = Key('queue-save-playlist-button');
const _removeMissingKey = Key('queue-remove-missing-button');

ColorScheme get _scheme => ColorScheme.fromSeed(seedColor: Colors.teal);

List<PlayableSource> _tracks(int count) => [
  for (var i = 0; i < count; i++) PlayableSource.file('/music/track$i.mp3'),
];

PlayQueueDrawer _drawer(PlaylistService playlist, List<String> calls) =>
    PlayQueueDrawer(
      playlist: playlist,
      hasCurrentFile: () => playlist.current != null,
      onShowMediaInfo: () {},
      onSetShuffle: (_) {},
      onClearQueue: () {},
      onActivateItem: (_) async => true,
      onRemoveItem: (_) {},
      onAddFiles: () => calls.add('files'),
      onAddFolder: (empty) => calls.add('folder:$empty'),
      onOpenPlaylist: (empty) => calls.add('playlist:$empty'),
      onSavePlaylist: () => calls.add('save'),
      onRemoveMissing: () => calls.add('missing'),
    );

Future<void> _open(
  WidgetTester tester,
  PlaylistService playlist,
  List<String> calls, {
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        key: scaffoldKey,
        drawer: _drawer(playlist, calls),
        body: const SizedBox.shrink(),
      ),
    ),
  );
  scaffoldKey.currentState!.openDrawer();
  await tester.pumpAndSettle();
}

List<Finder> _footerButtons({required bool filled}) => [
  find.widgetWithText(FilledButton, 'Add files…'),
  find.byKey(_addFolderKey),
  find.byKey(_openPlaylistKey),
  if (filled) ...[find.byKey(_savePlaylistKey), find.byKey(_removeMissingKey)],
];

void _expectOneRow(WidgetTester tester, {required bool filled}) {
  final drawer = tester.getRect(find.byType(Drawer));
  final buttons = _footerButtons(filled: filled);
  final firstCentre = tester.getCenter(buttons.first).dy;
  for (final button in buttons) {
    expect(
      (tester.getCenter(button).dy - firstCentre).abs(),
      lessThan(1),
      reason: 'footer buttons must share one row (filled: $filled)',
    );
    expect(tester.getRect(button).right, lessThanOrEqualTo(drawer.right));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  testWidgets('M3.1 footer is one row with an empty queue', (tester) async {
    final playlist = PlaylistService();
    addTearDown(playlist.dispose);
    await _open(tester, playlist, []);
    _expectOneRow(tester, filled: false);
    report.pass('M3.1');
  });

  testWidgets('M3.1 footer is one row with a filled queue', (tester) async {
    final playlist = PlaylistService()..replaceSources(_tracks(3));
    addTearDown(playlist.dispose);
    await _open(tester, playlist, []);
    _expectOneRow(tester, filled: true);
    for (final key in [
      _addFolderKey,
      _openPlaylistKey,
      _savePlaylistKey,
      _removeMissingKey,
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.width, closeTo(36, 0.5), reason: '$key width');
      expect(size.height, closeTo(36, 0.5), reason: '$key height');
    }
    report.pass('M3.1');
  });

  testWidgets('M3.2 Add files shows its label and calls onAddFiles', (
    tester,
  ) async {
    final calls = <String>[];
    final playlist = PlaylistService();
    addTearDown(playlist.dispose);
    await _open(tester, playlist, calls);
    expect(find.text('Add files…'), findsOneWidget);
    expect(find.byKey(_addFilesKey), findsOneWidget);
    await tester.tap(find.text('Add files…'));
    await tester.pump();
    expect(calls, ['files']);
    report.pass('M3.2');
  });

  testWidgets(
    'M3.3 empty queue passes playNow true from Open Folder and Open Playlist',
    (tester) async {
      final calls = <String>[];
      final playlist = PlaylistService();
      addTearDown(playlist.dispose);
      await _open(tester, playlist, calls);
      expect(find.byTooltip('Open Folder'), findsOneWidget);
      expect(find.byTooltip('Open Playlist'), findsOneWidget);
      await tester.tap(find.byKey(_addFolderKey));
      await tester.pump();
      await tester.tap(find.byKey(_openPlaylistKey));
      await tester.pump();
      expect(calls, ['folder:true', 'playlist:true']);
      report.pass('M3.3');
    },
  );

  testWidgets(
    'M3.3 filled queue passes playNow false from Open Folder and Open Playlist',
    (tester) async {
      final calls = <String>[];
      final playlist = PlaylistService()..replaceSources(_tracks(2));
      addTearDown(playlist.dispose);
      await _open(tester, playlist, calls);
      expect(find.byTooltip('Open Folder'), findsOneWidget);
      expect(find.byTooltip('Open Playlist'), findsOneWidget);
      await tester.tap(find.byKey(_addFolderKey));
      await tester.pump();
      await tester.tap(find.byKey(_openPlaylistKey));
      await tester.pump();
      expect(calls, ['folder:false', 'playlist:false']);
      report.pass('M3.3');
    },
  );

  testWidgets('M3.4 empty queue hides Save Playlist and Remove Missing', (
    tester,
  ) async {
    final playlist = PlaylistService();
    addTearDown(playlist.dispose);
    await _open(tester, playlist, []);
    expect(find.byKey(_savePlaylistKey), findsNothing);
    expect(find.byKey(_removeMissingKey), findsNothing);
    expect(find.byTooltip('Save Playlist'), findsNothing);
    expect(find.byTooltip('Remove missing'), findsNothing);
    report.pass('M3.4');
  });

  testWidgets(
    'M3.4 filled queue shows Save Playlist and Remove Missing with tooltips',
    (tester) async {
      final calls = <String>[];
      final playlist = PlaylistService()..replaceSources(_tracks(2));
      addTearDown(playlist.dispose);
      await _open(tester, playlist, calls);
      expect(find.byTooltip('Save Playlist'), findsOneWidget);
      expect(find.byTooltip('Remove missing'), findsOneWidget);

      await tester.tap(find.byKey(_savePlaylistKey));
      await tester.pump();
      expect(calls, ['save']);

      await tester.tap(find.byKey(_removeMissingKey));
      await tester.pump();
      expect(calls, ['save', 'missing']);
      report.pass('M3.4');
    },
  );

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('M3.5 footer does not overflow at text scale $scale', (
      tester,
    ) async {
      final playlist = PlaylistService()..replaceSources(_tracks(3));
      addTearDown(playlist.dispose);
      await _open(tester, playlist, [], textScale: scale);
      expect(tester.takeException(), isNull);
      _expectOneRow(tester, filled: true);
      report.pass('M3.5');
    });
  }

  testWidgets('M3.6 Open Folder uses the folder_open icon', (tester) async {
    final playlist = PlaylistService();
    addTearDown(playlist.dispose);
    await _open(tester, playlist, []);
    expect(find.byIcon(Icons.create_new_folder), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(_addFolderKey),
        matching: find.byIcon(Icons.folder_open),
      ),
      findsOneWidget,
    );
    report.pass('M3.6');
  });
}
