import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/playback/recent_entry_presentation.dart';
import 'package:dacx/screens/player/widgets/player_empty_state.dart';
import 'package:dacx/theme/window_visuals.dart';

import '../support/audit11_report.dart';

final report = Audit11Report(
  'empty-state',
  expectedIds: ['M1.9', 'M1.14', 'M1.15'],
);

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

PlayerEmptyState _empty() => PlayerEmptyState(
  tipDismissed: false,
  onDismissTip: () {},
  onOpenFile: () {},
  onOpenFolder: () {},
  onOpenPlaylist: () {},
  onOpenUrl: () {},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  testWidgets('M1.9 narrow windows never overflow the card', (tester) async {
    for (final size in const [Size(200, 200), Size(240, 400), Size(300, 600)]) {
      _setWindow(tester, size);
      await tester.pumpWidget(_app(_empty()));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$size');
    }
    report.pass('M1.9');
  });

  test('M1.14 fromStored does not throw on empty or whitespace input', () {
    for (final stored in ['', '   ', '\t\n']) {
      late RecentEntryPresentation entry;
      expect(
        () => entry = RecentEntryPresentation.fromStored(stored),
        returnsNormally,
      );
      expect(entry.title, stored);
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
}
