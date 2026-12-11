import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/widgets/seek_slider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/beta2_audit_preview_media_report.dart';

final report = Beta2AuditPreviewMediaReport(
  'preview-media',
  expectedIds: const [
    'B2-PM-1.1',
    'B2-PM-1.2',
    'B2-PM-1.3',
    'B2-PM-1.4',
    'B2-PM-1.5',
    'B2-PM-2.1',
    'B2-PM-3.1',
    'B2-PM-3.2',
    'B2-PM-3.3',
    'B2-PM-3.4',
  ],
);

const _mediaChannel = MethodChannel('run.rosie.dacx/media_session');

Uint8List _bytes(int marker) => Uint8List.fromList([marker]);

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition was not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> _settleLateWork() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_mediaChannel, (call) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_mediaChannel, null);
  });

  group('seek preview request lifetime', () {
    test('B2-PM-1.1 a same-timestamp capture from the old source cannot clear '
        'the new source pending request', () async {
      final gates = <Completer<Uint8List?>>[];
      final service = SeekPreviewService(
        captureForTesting: (key) {
          final gate = Completer<Uint8List?>();
          gates.add(gate);
          return gate.future;
        },
        ensureForTesting: () async {},
        openForTesting: (path) async {},
      );
      addTearDown(service.dispose);
      await service.setEnabled(true);
      await service.setSource('/media/source-a.mkv');

      final first = service.requestPreview(const Duration(seconds: 10));
      await _waitUntil(() => gates.length == 1);
      expect(gates, hasLength(1));

      await service.setSource('/media/source-b.mkv');
      final second = service.requestPreview(const Duration(seconds: 10));

      // Let the old source's capture return after B has a pending request at
      // the same quantized key.
      gates[0].complete(_bytes(1));
      await _waitUntil(() => gates.length == 2);
      gates[1].complete(_bytes(2));

      expect(await first, isNull);
      expect((await second)?.toList(), [2]);
      report.pass('B2-PM-1.1');
    });

    test('B2-PM-1.2 a late old-source capture cannot repopulate the new '
        'source cache through the capture seam', () async {
      final gates = <Completer<Uint8List?>>[];
      final service = SeekPreviewService(
        captureForTesting: (key) {
          final gate = Completer<Uint8List?>();
          gates.add(gate);
          return gate.future;
        },
        ensureForTesting: () async {},
        openForTesting: (path) async {},
      );
      addTearDown(service.dispose);
      await service.setEnabled(true);
      await service.setSource('/media/cache-a.mkv');

      final first = service.requestPreview(const Duration(seconds: 10));
      await _waitUntil(() => gates.length == 1);

      await service.setSource('/media/cache-b.mkv');
      gates[0].complete(_bytes(1));
      expect(await first, isNull);
      await _settleLateWork();

      // With the bug, A's late capture is sitting in the cleared cache and
      // this request completes from cache without a second capture.
      final second = service.requestPreview(const Duration(seconds: 10));
      await _waitUntil(() => gates.length == 2);
      gates[1].complete(_bytes(2));

      expect((await second)?.toList(), [2]);
      report.pass('B2-PM-1.2');
    });

    test(
      'B2-PM-1.3 disabling or disposing invalidates an in-flight capture and '
      'its cache write',
      () async {
        final gates = <Completer<Uint8List?>>[];
        final service = SeekPreviewService(
          captureForTesting: (key) {
            final gate = Completer<Uint8List?>();
            gates.add(gate);
            return gate.future;
          },
          ensureForTesting: () async {},
          openForTesting: (path) async {},
        );
        addTearDown(service.dispose);
        await service.setEnabled(true);
        await service.setSource('/media/dispose-a.mkv');

        final pending = service.requestPreview(const Duration(seconds: 10));
        await _waitUntil(() => gates.length == 1);

        await service.setEnabled(false);
        expect(await pending, isNull);

        // Reopen the source before the old capture returns. The cache is
        // cleared here, so only the generation check can stop the late bytes
        // from being inserted afterwards and serving the next request.
        await service.setEnabled(true);
        await service.setSource('/media/dispose-a.mkv');
        gates[0].complete(_bytes(1));
        await _settleLateWork();

        final second = service.requestPreview(const Duration(seconds: 10));
        await _waitUntil(() => gates.length == 2);
        gates[1].complete(_bytes(2));
        expect((await second)?.toList(), [2]);

        await service.dispose();
        expect(
          await service.requestPreview(const Duration(seconds: 10)),
          isNull,
        );
        report.pass('B2-PM-1.3');
      },
    );
  });

  group('seek preview serialization', () {
    test('B2-PM-1.4/B2-PM-1.5 foreground requests wait for the active prefetch '
        'capture, then prefetch resumes without overlap', () async {
      final gates = <int, Completer<Uint8List?>>{};
      final starts = <int>[];
      var active = 0;
      var maxActive = 0;
      final service = SeekPreviewService(
        captureForTesting: (key) async {
          starts.add(key);
          active++;
          if (active > maxActive) maxActive = active;
          try {
            final gate = gates.putIfAbsent(key, () => Completer<Uint8List?>());
            return await gate.future;
          } finally {
            active--;
          }
        },
        ensureForTesting: () async {},
        openForTesting: (path) async {},
      );
      addTearDown(service.dispose);
      await service.setEnabled(true);
      await service.setSource('/media/serialized.mkv');

      final first = service.requestPreview(const Duration(seconds: 10));
      await _waitUntil(() => starts.length == 1);
      expect(starts.single, 10000);
      gates[10000]!.complete(_bytes(1));
      expect((await first)?.toList(), [1]);

      // The completed request schedules +/- one quantum prefetch.
      await _waitUntil(() => starts.length >= 2);
      final prefetchKey = starts[1];
      expect(prefetchKey, anyOf(9000, 11000));

      final foreground = service.requestPreview(const Duration(seconds: 50));
      await Future<void>.delayed(const Duration(milliseconds: 200));

      // The debounce has elapsed, but the prefetch capture still owns the
      // hidden player, so the foreground seek must not have started.
      expect(starts, isNot(contains(50000)));
      expect(maxActive, 1);

      gates[prefetchKey]!.complete(_bytes(0));
      await _waitUntil(() => starts.contains(50000));
      expect(starts.indexOf(50000), 2);
      expect(maxActive, 1);

      gates[50000]!.complete(_bytes(50));
      expect((await foreground)?.toList(), [50]);

      // Foreground completed; queued prefetch work resumes serially.
      await _waitUntil(() => starts.length >= 4);
      expect(starts.indexOf(50000), 2);
      expect(maxActive, 1);

      await service.setEnabled(false);
      for (var i = 0; i < 8; i++) {
        final outstanding = gates.values
            .where((gate) => !gate.isCompleted)
            .toList(growable: false);
        if (outstanding.isEmpty) break;
        for (final gate in outstanding) {
          gate.complete(_bytes(0));
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await service.dispose();

      report.pass('B2-PM-1.4');
      report.pass('B2-PM-1.5');
    });
  });

  group('seek duration label semantics', () {
    testWidgets(
      'B2-PM-2.1 exposes the exact visible duration and keeps the toggle',
      (tester) async {
        var showRemaining = false;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: StatefulBuilder(
              builder: (context, setState) {
                return Scaffold(
                  body: Center(
                    child: SeekDurationLabel(
                      position: const Duration(seconds: 5),
                      duration: const Duration(seconds: 60),
                      showRemaining: showRemaining,
                      onToggle: () {
                        setState(() => showRemaining = !showRemaining);
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        );

        var semantics = tester.getSemantics(find.byType(SeekDurationLabel));
        expect(semantics.label, 'Total duration. Click to show remaining time');
        expect(semantics.value, '01:00');

        await tester.tap(find.byType(SeekDurationLabel));
        await tester.pump();

        semantics = tester.getSemantics(find.byType(SeekDurationLabel));
        expect(semantics.label, 'Remaining time. Click to show total duration');
        expect(semantics.value, '-00:55');
        report.pass('B2-PM-2.1');
      },
    );
  });

  group('media session command gating', () {
    test('B2-PM-3.1 disabled startup drops incoming commands', () async {
      final log = DebugLogService(isEnabled: () => false);
      final service = MediaSessionService(debugLog: log);
      addTearDown(service.dispose);

      await service.init(enabled: false);
      final received = <MediaSessionCommand>[];
      final subscription = service.commands.listen(received.add);
      addTearDown(subscription.cancel);

      service.dispatchIncomingCommandForTesting(
        const MediaSessionCommand('play', null),
      );
      await Future<void>.delayed(Duration.zero);

      expect(received, isEmpty);
      report.pass('B2-PM-3.1');
    });

    test('B2-PM-3.2 live disable and re-enable gate the service', () async {
      final log = DebugLogService(isEnabled: () => false);
      final service = MediaSessionService(debugLog: log);
      addTearDown(service.dispose);

      await service.init(enabled: true);
      final received = <MediaSessionCommand>[];
      final subscription = service.commands.listen(received.add);
      addTearDown(subscription.cancel);

      service.dispatchIncomingCommandForTesting(
        const MediaSessionCommand('play', null),
      );
      await Future<void>.delayed(Duration.zero);
      expect(received.map((command) => command.action).toList(), ['play']);

      await service.setEnabled(false);
      service.dispatchIncomingCommandForTesting(
        const MediaSessionCommand('pause', null),
      );
      await Future<void>.delayed(Duration.zero);
      expect(received.map((command) => command.action).toList(), ['play']);

      await service.setEnabled(true);
      service.dispatchIncomingCommandForTesting(
        const MediaSessionCommand('toggle', null),
      );
      await Future<void>.delayed(Duration.zero);
      expect(received.map((command) => command.action).toList(), [
        'play',
        'toggle',
      ]);
      report.pass('B2-PM-3.2');
    });

    test('B2-PM-3.3 Linux MPRIS gate starts disabled and reopens for every '
        'inbound command', () {
      final log = DebugLogService(isEnabled: () => false);
      final received = <MediaSessionCommand>[];
      final gate = MprisCommandGate(
        enabled: false,
        dispatch: received.add,
        log: log,
      );

      void fireEveryInboundCommand() {
        gate.play();
        gate.pause();
        gate.playPause();
        gate.next();
        gate.previous();
        gate.stop();
        gate.raise();
        gate.quit();
        gate.seekRelative(5000000);
        gate.setPosition(
          trackId: '/run/rosie/dacx/track/1',
          currentTrackId: '/run/rosie/dacx/track/1',
          positionMicros: 9000000,
        );
        gate.loopStatus('single');
        gate.shuffle(true);
        gate.volume(0.5);
        gate.playbackRate(1.5);
      }

      fireEveryInboundCommand();
      expect(received, isEmpty);

      gate.setEnabled(true);
      fireEveryInboundCommand();
      expect(
        received.map((command) => command.action),
        containsAll(const [
          'play',
          'pause',
          'toggle',
          'next',
          'previous',
          'stop',
          'raise',
          'quit',
          'seek_relative',
          'seek',
          'loop',
          'shuffle',
          'volume',
          'rate',
        ]),
      );
      final seekRelative = received.firstWhere(
        (command) => command.action == 'seek_relative',
      );
      expect(seekRelative.positionMs, 5000);
      final setPosition = received.firstWhere(
        (command) => command.action == 'seek',
      );
      expect(setPosition.positionMs, 9000);

      // A SetPosition for a different track is still rejected.
      gate.setPosition(
        trackId: '/run/rosie/dacx/track/other',
        currentTrackId: '/run/rosie/dacx/track/1',
        positionMicros: 12000000,
      );
      expect(
        received.where((command) => command.action == 'seek'),
        hasLength(1),
      );

      final beforeDisable = received.length;
      gate.setEnabled(false);
      fireEveryInboundCommand();
      expect(received, hasLength(beforeDisable));
      report.pass('B2-PM-3.3');
    });

    test('B2-PM-3.4 the Linux adapter is created with the post-probe enabled '
        'state', () {
      final source = File('lib/services/media_session_service.dart')
          .readAsStringSync();
      final initStart = source.indexOf('Future<void> init(');
      final probe = source.indexOf(
        'await runZonedGuarded(_mprisBaseNameTaken',
        initStart,
      );
      final adapter = source.indexOf('_MprisAdapter(', initStart);
      final enabledArgument = source.indexOf('enabled: _enabled', adapter);

      expect(initStart, isNonNegative);
      expect(probe, greaterThan(initStart));
      expect(adapter, greaterThan(probe));
      expect(enabledArgument, greaterThan(adapter));
      expect(
        source,
        contains(
          'if (!_enabled || _disposed || _commandsCtrl.isClosed) return;',
        ),
      );
      expect(source, contains('_gate = MprisCommandGate('));
      expect(source, contains('enabled: enabled,'));
      expect(source, contains('onPlay() async => _gate.play()'));
      report.pass('B2-PM-3.4');
    });
  });
}
