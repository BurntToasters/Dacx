import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/widgets/seek_slider.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_preview_graphics.failures.md`. The others need the
/// real engine: `integration_test/libmpv_contract_test.dart`.
final report = Audit13Report('preview-graphics', expectedIds: const ['M25.5']);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M25.5 the seek preview reads the current graphics setting', (
    tester,
  ) async {
    PlayerScreenHarness.configureDesktopViewport(tester);
    final services = await PlayerScreenHarness.createServices();
    services.settings.hwDec = 'no';
    final player = HeadlessPlayerService();
    await tester.pumpWidget(
      PlayerScreenHarness.wrap(
        settings: services.settings,
        debugLog: services.debugLog,
        updates: services.updates,
        playerService: player,
        initialPlaylistSources: [PlayableSource.file('/audit/one.mkv')],
        initialPendingLoad: PlayableSource.file('/audit/one.mkv'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    player.emitDuration(const Duration(minutes: 2));
    await tester.pump(const Duration(milliseconds: 400));

    final preview = tester
        .widget<SeekSliderWithHover>(find.byType(SeekSliderWithHover))
        .previewService!;
    expect(preview.hwDec(), 'no');
    services.settings.hwDec = 'auto-safe';
    expect(preview.hwDec(), 'auto-safe');
    report.pass('M25.5');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
