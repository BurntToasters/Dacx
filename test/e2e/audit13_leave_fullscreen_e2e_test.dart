import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_leave_fullscreen.failures.md`.
final report = Audit13Report(
  'leave-fullscreen',
  expectedIds: const ['M31.1', 'M31.2', 'M31.3', 'M31.4'],
);

const _channel = PlayerScreenHarness.windowManagerChannel;

/// Switches to and from fullscreen as a Mac does: requests during an
/// animation are ignored, and an event follows when it is over.
class _MacWindow {
  _MacWindow(this.tester, this.animation, this.lateLeave) {
    PlayerScreenHarness.windowReply = (call) {
      if (call.method == 'setFullScreen') {
        request((call.arguments as Map)['isFullScreen'] as bool);
        return true;
      }
      return call.method == 'isFullScreen' ? fullscreen : null;
    };
  }

  final WidgetTester tester;
  final Duration animation;

  /// How long after the animation the event for leaving arrives.
  final Duration lateLeave;

  bool fullscreen = false;
  bool _animating = false;

  void request(bool value) {
    if (_animating || value == fullscreen) return;
    fullscreen = value;
    _animating = true;
    Timer(animation, () => _animating = false);
    Timer(
      value ? animation : animation + lateLeave,
      () => _send(value ? 'enter-full-screen' : 'leave-full-screen'),
    );
  }

  void _send(String event) {
    unawaited(
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(
          MethodCall('onEvent', {'eventName': event}),
        ),
        (_) {},
      ),
    );
  }
}

Future<void> _wait(WidgetTester tester, int ms) async {
  for (var elapsed = 0; elapsed < ms; elapsed += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<_MacWindow> _start(
  WidgetTester tester, {
  required int animation,
  int lateLeave = 0,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final window = _MacWindow(
    tester,
    Duration(milliseconds: animation),
    Duration(milliseconds: lateLeave),
  );
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: HeadlessPlayerService(),
      initialLoadedSource: PlayableSource.file('/audit/film.mkv'),
    ),
  );
  await _wait(tester, 500);
  return window;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 6));
}

const _overlay = ValueKey('fullscreen-title-overlay');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  if (!Platform.isMacOS) return;
  tearDownAll(report.write);

  testWidgets('M31.1 M31.4 Escape works during a slow animation', (
    tester,
  ) async {
    final window = await _start(tester, animation: 4000);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await _wait(tester, 200);
    expect(window.fullscreen, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _wait(tester, 10000);
    expect(window.fullscreen, isFalse);
    report.pass('M31.1');
    expect(find.byKey(_overlay), findsNothing);
    report.pass('M31.4');
    await _close(tester);
  });

  testWidgets('M31.2 M31.3 Escape works after a late event', (tester) async {
    final window = await _start(tester, animation: 700, lateLeave: 400);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await _wait(tester, 1000);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _wait(tester, 900);
    // The event for leaving is still to come.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await _wait(tester, 300);
    expect(window.fullscreen, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _wait(tester, 4000);
    expect(window.fullscreen, isFalse);
    expect(find.byKey(_overlay), findsNothing);
    report.pass('M31.2');

    // The green button of the window.
    window.request(true);
    await _wait(tester, 4000);
    expect(window.fullscreen, isTrue);
    expect(find.byKey(_overlay), findsOneWidget);
    report.pass('M31.3');
    await _close(tester);
  });
}
