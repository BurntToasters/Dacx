import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/player/widgets/play_queue_drawer.dart';
import 'package:dacx/screens/player/widgets/player_bottom_dock.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/playlist_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'queue-removal',
  expectedIds: [for (var i = 1; i <= 5; i++) 'M12.$i'],
);

class _Rig {
  _Rig(this.tester, this.dir, this.player, this.commands);

  final WidgetTester tester;
  final Directory dir;
  final HeadlessPlayerService player;
  final StreamController<MediaSessionCommand> commands;

  PlaylistService get queue =>
      tester.widget<PlayQueueDrawer>(find.byType(PlayQueueDrawer)).playlist;

  List<String> get opened => [
    for (final call in player.openCalls) p.basename(call.path),
  ];

  Future<void> wait([int ms = 400]) async {
    for (var elapsed = 0; elapsed < ms; elapsed += 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> send(String action) async {
    commands.add(MediaSessionCommand(action, null));
    await wait();
  }

  Future<void> openDrawer() async {
    tester.state<ScaffoldState>(find.byType(Scaffold).first).openEndDrawer();
    await wait();
  }

  void delete(String name) => File(p.join(dir.path, name)).deleteSync();

  /// Presses Delete on the row at [index], like a keyboard user.
  Future<void> removeRow(int index) async {
    final row = find.byKey(
      ValueKey('queue-$index-${queue.items[index].value}'),
    );
    Focus.of(
      tester.element(
        find.descendant(of: row, matching: find.byType(InkWell)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await wait();
  }

  Future<void> removeMissing() async {
    await tester.tap(find.byTooltip('Remove missing'));
    await wait();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await wait(5000);
  }
}

/// Plays item [start] of a queue of real files named [names].
Future<_Rig> _play(
  WidgetTester tester,
  List<String> names, {
  int start = 0,
}) async {
  final dir = Directory.systemTemp.createTempSync('dacx-queue-removal-');
  addTearDown(() => dir.deleteSync(recursive: true));
  for (final name in names) {
    File(p.join(dir.path, name)).writeAsBytesSync([0]);
  }
  final sources = [
    for (final name in names) PlayableSource.file(p.join(dir.path, name)),
  ];
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = HeadlessPlayerService();
  final commands = StreamController<MediaSessionCommand>.broadcast();
  addTearDown(commands.close);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialPlaylistSources: sources,
      initialPendingLoad: sources.first,
      mediaSessionCommandsForTesting: commands,
    ),
  );
  final rig = _Rig(tester, dir, player, commands);
  await rig.wait();
  for (var i = 0; i < start; i++) {
    await rig.send('next');
  }
  final queue = tester
      .widget<PlayerBottomDock>(find.byType(PlayerBottomDock))
      .playlist!;
  expect(queue.index, start);
  expect(rig.opened, names.take(start + 1));
  await rig.openDrawer();
  return rig;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M12.1 removing the highlighted item after Stop stays silent', (
    tester,
  ) async {
    final rig = await _play(tester, ['a.mp3', 'b.mp3', 'c.mp3']);
    await rig.send('stop');
    await rig.removeRow(0);
    expect(rig.queue.items, hasLength(2));
    expect(rig.opened, ['a.mp3']);
    report.pass('M12.1');
    await rig.close();
  });

  testWidgets('M12.2 "Remove missing" after Stop stays silent', (tester) async {
    final rig = await _play(tester, ['a.mp3', 'b.mp3', 'c.mp3']);
    await rig.send('stop');
    rig.delete('a.mp3');
    await rig.removeMissing();
    expect(rig.queue.items, hasLength(2));
    expect(rig.opened, ['a.mp3']);
    report.pass('M12.2');
    await rig.close();
  });

  testWidgets('M12.3 removing the playing item moves on', (tester) async {
    final rig = await _play(tester, ['a.mp3', 'b.mp3', 'c.mp3']);
    await rig.removeRow(0);
    expect(rig.opened, ['a.mp3', 'b.mp3']);
    rig.delete('b.mp3');
    await rig.removeMissing();
    expect(rig.opened, ['a.mp3', 'b.mp3', 'c.mp3']);
    report.pass('M12.3');
    await rig.close();
  });

  testWidgets('M12.4 "Remove missing" keeps the place among duplicates', (
    tester,
  ) async {
    final rig = await _play(tester, [
      'a.mp3',
      'gone.mp3',
      'b.mp3',
      'a.mp3',
      'c.mp3',
    ], start: 3);
    rig.delete('gone.mp3');
    await rig.removeMissing();
    expect(rig.queue.index, 2);
    await rig.send('next');
    expect(rig.opened.last, 'c.mp3');
    report.pass('M12.4');
    await rig.close();
  });

  testWidgets('M12.5 "Remove missing" goes on with the next remaining file', (
    tester,
  ) async {
    final rig = await _play(tester, [
      'gone1.mp3',
      'gone2.mp3',
      'x.mp3',
      'y.mp3',
      'z.mp3',
    ], start: 1);
    rig
      ..delete('gone1.mp3')
      ..delete('gone2.mp3');
    await rig.removeMissing();
    expect(rig.opened.last, 'x.mp3');
    report.pass('M12.5');
    await rig.close();
  });
}
