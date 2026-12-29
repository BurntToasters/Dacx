import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/screens/player_screen.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/player_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/update_service.dart';

import '../test/support/audit13_report.dart';

/// Real engine and window, used for a long time.
///
/// Failure modes: `test/e2e/audit13_endurance.failures.md`.
final report = Audit13Report(
  'endurance',
  expectedIds: const [
    'M45.1',
    'M45.2',
    'M45.3',
    'M45.4',
    'M45.5',
    'M45.6',
    'M45.7',
  ],
);

final _samples = <String, List<_Sample>>{};

class _Sample {
  const _Sample(this.step, this.memoryMb, this.files, this.threads);
  final int step;
  final double memoryMb;
  final int files;
  final int threads;
}

typedef _RusageNative = Int32 Function(Int32, Int32, Pointer<Uint8>);
typedef _Rusage = int Function(int, int, Pointer<Uint8>);
typedef _PidInfoNative = Int32 Function(
  Int32,
  Int32,
  Uint64,
  Pointer<Uint8>,
  Int32,
);
typedef _PidInfo = int Function(int, int, int, Pointer<Uint8>, int);

/// Memory in MB, open files and threads. The sandbox blocks tools such as ps,
/// so this asks macOS about its own process (see libproc.h).
(double, int, int) _macUsage() {
  final lib = DynamicLibrary.process();
  final rusage = lib.lookupFunction<_RusageNative, _Rusage>('proc_pid_rusage');
  final info = lib.lookupFunction<_PidInfoNative, _PidInfo>('proc_pidinfo');
  const size = 65536;
  final buffer = calloc<Uint8>(size);
  try {
    if (rusage(pid, 0, buffer) != 0) throw StateError('proc_pid_rusage');
    // ri_phys_footprint, what Activity Monitor shows.
    final memory = (buffer + 72).cast<Uint64>().value / 1048576;
    // PROC_PIDTASKINFO, pti_threadnum.
    if (info(pid, 4, 0, buffer, size) <= 0) throw StateError('task info');
    final threads = (buffer + 84).cast<Int32>().value;
    // PROC_PIDLISTFDS, eight bytes for each file.
    final files = info(pid, 1, 0, buffer, size) ~/ 8;
    return (memory, files, threads);
  } finally {
    calloc.free(buffer);
  }
}

Future<_Sample> _measure(String part, int step) async {
  final double memory;
  final int files;
  final int threads;
  if (Platform.isMacOS) {
    (memory, files, threads) = _macUsage();
  } else {
    memory = ProcessInfo.currentRss / 1048576;
    files = Directory('/proc/self/fd').listSync().length;
    threads = Directory('/proc/self/task').listSync().length;
  }
  final sample = _Sample(step, memory, files, threads);
  _samples.putIfAbsent(part, () => []).add(sample);
  debugPrint(
    'ENDURANCE $part $step '
    '${memory.toStringAsFixed(0)} MB, $files files, $threads threads',
  );
  return sample;
}

double _median(List<num> values) {
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2].toDouble();
}

/// Growth from the second quarter of the samples to the last quarter.
({double memory, double files, double threads}) _growth(String part) {
  final all = _samples[part]!;
  final quarter = all.length ~/ 4;
  final early = all.sublist(quarter, quarter * 2);
  final late = all.sublist(all.length - quarter);
  double of(num Function(_Sample) pick) =>
      _median(late.map(pick).toList()) - _median(early.map(pick).toList());
  return (
    memory: of((s) => s.memoryMb),
    files: of((s) => s.files),
    threads: of((s) => s.threads),
  );
}

Future<bool> _until(
  bool Function() check, {
  Duration limit = const Duration(seconds: 15),
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < limit) {
    if (check()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return check();
}

Future<PlayerService> _engine() async {
  final service = PlayerService();
  await service.setProperty('ao', 'null');
  return service;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  tearDownAll(() {
    report.write();
    // The macOS sandbox keeps the report file inside the app container.
    debugPrint('ENDURANCE report ${jsonEncode(report.toJson())}');
  });

  final folder = Platform.environment['DACX_E2E_MEDIA'] ?? '';
  final cycles =
      int.tryParse(Platform.environment['DACX_E2E_CYCLES'] ?? '') ?? 200;
  late List<String> media;
  final errors = <String>[];

  setUpAll(() async {
    if (folder.isEmpty) fail('DACX_E2E_MEDIA is required');
    media =
        Directory(folder)
            .listSync()
            .whereType<File>()
            .map((file) => p.normalize(p.absolute(file.path)))
            .where((path) => !p.basename(path).startsWith('.'))
            .toList()
          ..sort();
    expect(media.length, greaterThan(1));
    // Recents and saved positions of this run stay out of the real ones.
    final data = Directory.systemTemp.createTempSync('dacx-endurance-');
    InstanceModeService.setFlagDirForTesting(data.path);
    addTearDown(() {
      InstanceModeService.setFlagDirForTesting(null);
      data.deleteSync(recursive: true);
    });
    MediaKit.ensureInitialized();
    await windowManager.ensureInitialized();
    await windowManager.show();
  });

  Future<SettingsService> settings() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    return SettingsService(await SharedPreferences.getInstance())
      ..loopMode = LoopMode.loop
      ..seekPreviewEnabled = true;
  }

  Widget app(
    SettingsService settings,
    PlayerService player,
    StreamController<MediaSessionCommand> commands,
  ) {
    final log = DebugLogService(isEnabled: () => false);
    return MaterialApp(
      key: UniqueKey(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PlayerScreen(
        settings: settings,
        debugLog: log,
        updateService: UpdateService(
          debugLog: log,
          debugSource: 'endurance',
          httpGet: (_, {headers}) async => throw StateError('offline'),
        ),
        playerService: player,
        initialFile: media.first,
        initialQueueFiles: media.sublist(1),
        mediaSessionCommandsForTesting: commands,
      ),
    );
  }

  testWidgets('a long session does not grow', (tester) async {
    await tester.runAsync(() async {
      final config = await settings();
      final player = await _engine();
      final commands = StreamController<MediaSessionCommand>.broadcast();
      var duration = Duration.zero;
      var position = Duration.zero;
      final subscriptions = [
        player.errorStream.listen((e) => errors.add('$e')),
        player.engineErrorStream.listen((e) => errors.add('engine: $e')),
        player.durationStream.listen((value) => duration = value),
        player.positionStream.listen((value) => position = value),
      ];
      runApp(app(config, player, commands));
      expect(await _until(() => position > Duration.zero), isTrue);

      final every = (cycles / 20).ceil();
      for (var i = 1; i <= cycles; i++) {
        duration = Duration.zero;
        position = Duration.zero;
        commands.add(const MediaSessionCommand('next', null));
        expect(
          await _until(
            () => duration > Duration.zero && position > Duration.zero,
          ),
          isTrue,
          reason: 'open $i did not start',
        );
        // Long enough for album art, chapters and the preview player.
        await Future<void>.delayed(const Duration(milliseconds: 150));
        if (i % every == 0) await _measure('open', i);
      }

      for (var i = 1; i <= cycles * 5; i++) {
        commands.add(MediaSessionCommand('seek', (i * 7919) % 25000));
        if (i % 10 == 0) {
          commands.add(const MediaSessionCommand('pause', null));
          commands.add(const MediaSessionCommand('play', null));
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if (i % (every * 5) == 0) await _measure('seek', i);
      }

      position = Duration.zero;
      duration = Duration.zero;
      commands.add(const MediaSessionCommand('next', null));
      expect(await _until(() => position > Duration.zero), isTrue);
      report.pass('M45.6');

      runApp(const SizedBox.shrink());
      await Future<void>.delayed(const Duration(seconds: 1));
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await commands.close();
    });
    expect(tester.takeException(), isNull);
    final open = _growth('open');
    final seek = _growth('seek');
    debugPrint('ENDURANCE growth open $open seek $seek errors $errors');
    // Half the run lies between the two groups of samples.
    expect(open.memory, lessThan(cycles * 0.1), reason: 'MB per opened file');
    report.pass('M45.1');
    expect(open.files, lessThan(5));
    expect(open.threads, lessThan(8));
    report.pass('M45.2');
    expect(seek.memory, lessThan(20));
    report.pass('M45.5');
    expect(errors, isEmpty);
    report.pass('M45.7');
  }, timeout: const Timeout(Duration(minutes: 40)));

  testWidgets('seek previews clean up', (tester) async {
    await tester.runAsync(() async {
      final videos = media
          .where((path) => !path.endsWith('.mp3') && !path.endsWith('.wav'))
          .toList();
      final previews = SeekPreviewService();
      final rounds = (cycles / 4).ceil();
      final every = (rounds / 20).ceil();
      var shown = 0;
      for (var i = 1; i <= rounds; i++) {
        await previews.setEnabled(true);
        await previews.setSource(videos[i % videos.length]);
        for (var second = 1; second <= 5; second++) {
          final image = await previews
              .requestPreview(Duration(seconds: second * 4))
              .timeout(const Duration(seconds: 10), onTimeout: () => null);
          if (image != null) shown++;
        }
        if (i.isEven) await previews.setEnabled(false);
        if (i % every == 0) await _measure('preview', i);
      }
      await previews.dispose();
      expect(shown, greaterThan(rounds * 4));
    });
    final growth = _growth('preview');
    debugPrint('ENDURANCE growth preview $growth');
    expect(growth.memory, lessThan(40));
    expect(growth.files, lessThan(5));
    expect(growth.threads, lessThan(8));
    report.pass('M45.3');
  }, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('a closed player screen is gone', (tester) async {
    await tester.runAsync(() async {
      final rounds = (cycles / 5).ceil();
      final every = (rounds / 20).ceil();
      for (var i = 1; i <= rounds; i++) {
        final config = await settings();
        final player = await _engine();
        final commands = StreamController<MediaSessionCommand>.broadcast();
        var position = Duration.zero;
        final subscription = player.positionStream.listen(
          (value) => position = value,
        );
        runApp(app(config, player, commands));
        expect(
          await _until(() => position > Duration.zero),
          isTrue,
          reason: 'screen $i did not play',
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        runApp(const SizedBox.shrink());
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await subscription.cancel();
        await commands.close();
        config.dispose();
        if (i % every == 0) await _measure('screen', i);
      }
    });
    expect(tester.takeException(), isNull);
    final growth = _growth('screen');
    debugPrint('ENDURANCE growth screen $growth');
    expect(growth.memory, lessThan(40));
    expect(growth.files, lessThan(5));
    expect(growth.threads, lessThan(8));
    report.pass('M45.4');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
