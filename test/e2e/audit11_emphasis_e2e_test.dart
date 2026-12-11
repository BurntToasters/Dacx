import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/player/widgets/audio_now_playing_view.dart';
import 'package:dacx/screens/player/widgets/player_empty_state.dart';
import 'package:dacx/screens/player/widgets/recent_files_list.dart';
import 'package:dacx/theme/emphasis_colors.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/queue_item_tile.dart';

import '../support/audit11_report.dart';

final report = Audit11Report('emphasis', expectedIds: ['M6.1', 'M6.2', 'M6.3']);

const _tolerance = 0.005;
const _tokenFile = 'lib/theme/emphasis_colors.dart';
final _alphaCall = RegExp(r'onSurface\s*\.withValues\(\s*alpha:');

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

Color _textColor(WidgetTester tester, Finder finder) {
  return tester.widget<Text>(finder).style!.color!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  test('M6.1 each token alpha matches the shared scale', () {
    expect(_scheme.textStrong.a, closeTo(0.88, _tolerance), reason: 'strong');
    expect(_scheme.textMedium.a, closeTo(0.74, _tolerance), reason: 'medium');
    expect(_scheme.textMuted.a, closeTo(0.60, _tolerance), reason: 'muted');
    expect(_scheme.textFaint.a, closeTo(0.40, _tolerance), reason: 'faint');
    expect(_scheme.hoverFill.a, closeTo(0.08, _tolerance), reason: 'hover');
    expect(_scheme.subtleFill.a, closeTo(0.04, _tolerance), reason: 'subtle');
    report.pass('M6.1');
  });

  test('M6.2 no lib file applies alpha to onSurface outside the tokens', () {
    final hits = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      if (path.endsWith(_tokenFile)) continue;
      if (_alphaCall.hasMatch(entity.readAsStringSync())) hits.add(path);
    }
    expect(hits, isEmpty, reason: 'files with onSurface.withValues(alpha:');
    report.pass('M6.2');
  });

  testWidgets('M6.3 sampled widgets use their emphasis token', (tester) async {
    final scheme = _scheme;
    _setWindow(tester, const Size(800, 900));

    await tester.pumpWidget(
      _app(
        AudioNowPlayingView(
          showAlbumArt: false,
          source: PlayableSource.file('/music/some-file.mp3'),
          mediaDisplayTitle: 'Song',
          mediaDisplayArtist: 'Artist',
          videoController: null,
          album: 'Album',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final audioTitle = _textColor(tester, find.byKey(const Key('audio-title')));
    final audioArtist = _textColor(
      tester,
      find.byKey(const Key('audio-artist')),
    );
    final audioCaption = _textColor(
      tester,
      find.byKey(const Key('audio-caption')),
    );
    expect(audioTitle, scheme.textStrong, reason: 'audio title');
    expect(audioArtist, scheme.textMedium, reason: 'audio artist');
    expect(audioCaption, scheme.textMuted, reason: 'audio caption');

    await tester.pumpWidget(
      _app(
        PlayerEmptyState(
          tipDismissed: false,
          onDismissTip: () {},
          onOpenFile: () {},
          onOpenFolder: () {},
          onOpenPlaylist: () {},
          onOpenUrl: () {},
          onReopenLast: () {},
          recentFiles: const ['/music/album/track.mp3'],
          onOpenRecent: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      _textColor(tester, find.text('Recent')),
      scheme.textMuted,
      reason: 'empty-state Recent label',
    );
    expect(
      _textColor(tester, find.text('album')),
      scheme.textMuted,
      reason: 'recent row location',
    );
    final fill = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(RecentFilesList),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(fill.color, scheme.subtleFill, reason: 'recents list fill');

    await tester.pumpWidget(
      _app(
        QueueItemTile(
          name: 'Track',
          isCurrent: false,
          isUrl: false,
          playLabel: 'Play',
          removeLabel: 'Remove',
          reorderLabel: 'Reorder',
          colorScheme: scheme,
          onActivate: () {},
          onRemove: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final handle = tester.widget<Icon>(find.byIcon(Icons.drag_handle));
    expect(handle.color, scheme.textFaint, reason: 'queue drag handle');
    report.pass('M6.3');
  });
}
