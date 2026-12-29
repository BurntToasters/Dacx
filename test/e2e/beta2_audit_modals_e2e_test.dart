import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/screens/player_screen.dart';
import 'package:dacx/screens/settings_screen.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/error_log_store.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/self_update_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/update_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/update_progress_dialog.dart';

import '../support/audit9_report.dart';
import '../support/beta2_audit_modals_harness.dart';
import '../support/player_screen_harness.dart';

final _l10n = lookupAppLocalizations(const Locale('en'));

const _releaseUrl =
    'https://github.com/BurntToasters/Dacx/releases/tag/v1.1.0-beta.2';

final class _Beta2AuditModalsReport extends Audit9Report {
  _Beta2AuditModalsReport()
    : super(
        'audit-modals',
        expectedIds: [for (var i = 1; i <= 19; i++) 'AM-$i'],
      );

  static const candidateVersion = '1.1.0-beta.2';

  @override
  String get filePrefix => 'beta2';

  @override
  String get schemaId => 'dacx.e2e.beta2.audit-modals.v1';

  @override
  Map<String, Object?> toJson() {
    final json = super.toJson();
    final missing = json['missing'] as List<Object?>;
    return {
      ...json,
      'version': candidateVersion,
      'scenario_complete': missing.isEmpty,
    };
  }
}

final report = _Beta2AuditModalsReport();

/// The real `SettingsScreen` renders `CustomTitleBar`, whose `initState` asks
/// `window_manager` whether the window is maximized. Plugin registrations do
/// not exist under `flutter test`, so the call must be answered here or it
/// fails with `MissingPluginException`.
const _windowManagerChannel = MethodChannel('window_manager');

void _installWindowManagerMock() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_windowManagerChannel, (call) async {
        if (call.method == 'isMaximized') return false;
        return null;
      });
}

void _uninstallWindowManagerMock() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_windowManagerChannel, null);
}

UpdateInfo _info() =>
    const UpdateInfo(version: '1.1.0-beta.2', url: _releaseUrl, notes: '');

class _GatedUpdateService extends SelfUpdateService {
  _GatedUpdateService(this.started, this.result);

  final Completer<void> started;
  final Completer<SelfUpdateResult> result;

  @override
  Future<SelfUpdateResult> applyUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) {
    if (!started.isCompleted) started.complete();
    return result.future;
  }
}

class _ResultUpdateService extends SelfUpdateService {
  _ResultUpdateService(this.result);

  final SelfUpdateResult result;

  @override
  Future<SelfUpdateResult> applyUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async => result;
}

class _ThrowingResetSettings extends SettingsService {
  _ThrowingResetSettings(super.prefs);

  @override
  Future<void> resetAll() async {
    throw const FileSystemException('injected reset failure');
  }
}

Future<
  ({SettingsService settings, DebugLogService debugLog, UpdateService updates})
>
_services() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsService(prefs);
  final debugLog = DebugLogService(isEnabled: () => false);
  final updates = UpdateService(
    debugLog: debugLog,
    debugSource: 'beta2_audit_modals',
  );
  return (settings: settings, debugLog: debugLog, updates: updates);
}

ThemeData _theme() {
  final scheme = ColorScheme.fromSeed(seedColor: Colors.blueGrey);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    extensions: [
      WindowVisuals.fromScheme(scheme, blurEnabled: false, blurStrength: 0),
    ],
  );
}

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: _theme(),
  home: home,
);

Widget _settingsApp(SettingsService settings, DebugLogService debugLog) {
  final updates = UpdateService(
    debugLog: debugLog,
    debugSource: 'beta2_audit_modals',
  );
  return _app(
    SettingsScreen(
      settings: settings,
      debugLog: debugLog,
      updateService: updates,
    ),
  );
}

Future<void> _pumpSettings(
  WidgetTester tester,
  SettingsService settings,
  DebugLogService debugLog,
) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_settingsApp(settings, debugLog));
  await tester.pumpAndSettle();
}

Future<void> _resetSettings(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.text(_l10n.settingsResetDefaults),
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(find.text(_l10n.settingsResetDefaults));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, _l10n.actionReset));
  await tester.pumpAndSettle();
}

List<List<String>> _captureJumpList() {
  final calls = <List<String>>[];
  final original = SettingsScreen.jumpListWriter;
  SettingsScreen.jumpListWriter = (paths) async => calls.add(paths);
  addTearDown(() => SettingsScreen.jumpListWriter = original);
  return calls;
}

Future<void> _pressCtrlComma(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.comma);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  // A gated update dialog keeps its indeterminate progress indicator
  // animating, so pumpAndSettle cannot be used while it is on screen. Pump a
  // bounded window instead: it covers the 340 ms settings route transition
  // without requiring the tree to go idle.
  for (var i = 0; i < 16; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _drain([int rounds = 24]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Widget tests run inside a fake-async zone: the continuations of real file
/// I/O (for example the pending-marker write that [triggerUpdateAction] awaits
/// before it returns) only run when the test yields to the real event loop and
/// then flushes the fake queue again. Poll [done] with both.
Future<void> _realIoDelay(WidgetTester tester, bool Function() done) async {
  final budget = Stopwatch()..start();
  while (!done() && budget.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pump();
}

Future<void> _pumpPlayer(
  WidgetTester tester,
  SettingsService settings,
  DebugLogService debugLog,
  UpdateService updates,
  HeadlessPlayerService player,
) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: settings,
      debugLog: debugLog,
      updates: updates,
      playerService: player,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  late Directory tempRoot;

  setUp(() {
    installBeta2AuditModalsPlatformMocks();
    _installWindowManagerMock();
    tempRoot = Directory.systemTemp.createTempSync('beta2_audit_modals_');
    SelfUpdateService.updateCacheDirOverride = Directory(
      p.join(tempRoot.path, 'updates'),
    );
  });

  tearDown(() {
    uninstallBeta2AuditModalsPlatformMocks();
    _uninstallWindowManagerMock();
    SelfUpdateService.updateCacheDirOverride = null;
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  group('update modal route ownership', () {
    testWidgets(
      'AM-1 a covered progress dialog completes its own route once and '
      'leaves the Settings route above it intact',
      (tester) async {
        final services = await _services();
        addTearDown(services.settings.dispose);
        final started = Completer<void>();
        final result = Completer<SelfUpdateResult>();
        final finished = Completer<void>();
        var exitCalls = 0;

        await tester.pumpWidget(
          _app(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    await triggerUpdateAction(
                      context: context,
                      info: _info(),
                      updateService: services.updates,
                      channelName: 'beta',
                      updateServiceFactory: () =>
                          _GatedUpdateService(started, result),
                      selfUpdateSupported: true,
                      updateExit: () async => exitCalls++,
                    );
                    if (!finished.isCompleted) finished.complete();
                  },
                  child: const Text('start-update'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('start-update'));
        await tester.pump();
        await tester.pump();
        expect(started.isCompleted, isTrue);
        expect(find.byType(UpdateProgressDialog), findsOneWidget);
        expect(UpdateProgressDialog.hasActiveBlockingModal, isTrue);

        final dialogContext = tester.element(find.byType(UpdateProgressDialog));
        unawaited(
          Navigator.of(dialogContext).push(
            MaterialPageRoute<void>(
              builder: (_) => SettingsScreen(
                settings: services.settings,
                debugLog: services.debugLog,
                updateService: services.updates,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        result.complete(const SelfUpdateResult(SelfUpdateOutcome.spawned));
        await tester.pumpAndSettle();
        await _realIoDelay(tester, () => finished.isCompleted);
        expect(
          finished.isCompleted,
          isTrue,
          reason: 'triggerUpdateAction did not return',
        );

        expect(exitCalls, 1);
        expect(find.byType(UpdateProgressDialog), findsNothing);
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(
          File(p.join(tempRoot.path, 'updates', 'update_pending.json'))
              .existsSync(),
          isTrue,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        report.pass('AM-1');
      },
    );

    testWidgets(
      'AM-2 failed-update manual download completes only the dialog route '
      'and returns the failure result',
      (tester) async {
        final service = _ResultUpdateService(
          const SelfUpdateResult(SelfUpdateOutcome.spawnFailed),
        );
        SelfUpdateResult? result;
        var done = false;
        var manualCalls = 0;

        await tester.pumpWidget(
          _app(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showDialog<SelfUpdateResult>(
                      context: context,
                      barrierDismissible: false,
                      builder: (_) => UpdateProgressDialog(
                        info: _info(),
                        service: service,
                        onManualDownload: () => manualCalls++,
                        cancelSupported: false,
                      ),
                    );
                    done = true;
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.byType(UpdateProgressDialog), findsOneWidget);

        await tester.tap(find.text(_l10n.updateDialogDownloadManually));
        await tester.pumpAndSettle();

        expect(done, isTrue);
        expect(manualCalls, 1);
        expect(result?.outcome, SelfUpdateOutcome.spawnFailed);
        expect(find.byType(UpdateProgressDialog), findsNothing);
        report.pass('AM-2');
      },
    );

    testWidgets(
      'AM-3 Ctrl+, does not push Settings above an active update modal',
      (tester) async {
        PlayerScreenHarness.installChannelMocks();
        addTearDown(PlayerScreenHarness.uninstallChannelMocks);
        final services = await PlayerScreenHarness.createServices();
        addTearDown(services.settings.dispose);
        final player = HeadlessPlayerService();
        addTearDown(player.dispose);
        await _pumpPlayer(
          tester,
          services.settings,
          services.debugLog,
          services.updates,
          player,
        );

        final started = Completer<void>();
        final result = Completer<SelfUpdateResult>();
        final playerContext = tester.element(find.byType(PlayerScreen));
        unawaited(
          triggerUpdateAction(
            context: playerContext,
            info: _info(),
            updateService: services.updates,
            channelName: 'beta',
            updateServiceFactory: () => _GatedUpdateService(started, result),
            selfUpdateSupported: true,
            updateExit: () async {},
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(started.isCompleted, isTrue);
        expect(find.byType(UpdateProgressDialog), findsOneWidget);

        await _pressCtrlComma(tester);
        expect(find.byType(SettingsScreen), findsNothing);
        expect(find.byType(UpdateProgressDialog), findsOneWidget);

        result.complete(const SelfUpdateResult(SelfUpdateOutcome.cancelled));
        await tester.pumpAndSettle();
        expect(find.byType(UpdateProgressDialog), findsNothing);
        expect(UpdateProgressDialog.hasActiveBlockingModal, isFalse);
        report.pass('AM-3');
      },
    );

    testWidgets(
      'AM-4 Ctrl+, works once the update modal is gone and preserves the '
      'existing Settings dedup',
      (tester) async {
        PlayerScreenHarness.installChannelMocks();
        addTearDown(PlayerScreenHarness.uninstallChannelMocks);
        final services = await PlayerScreenHarness.createServices();
        addTearDown(services.settings.dispose);
        final player = HeadlessPlayerService();
        addTearDown(player.dispose);
        await _pumpPlayer(
          tester,
          services.settings,
          services.debugLog,
          services.updates,
          player,
        );

        final started = Completer<void>();
        final result = Completer<SelfUpdateResult>();
        final playerContext = tester.element(find.byType(PlayerScreen));
        unawaited(
          triggerUpdateAction(
            context: playerContext,
            info: _info(),
            updateService: services.updates,
            channelName: 'beta',
            updateServiceFactory: () => _GatedUpdateService(started, result),
            selfUpdateSupported: true,
            updateExit: () async {},
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(started.isCompleted, isTrue);

        await _pressCtrlComma(tester);
        expect(find.byType(SettingsScreen), findsNothing);
        result.complete(const SelfUpdateResult(SelfUpdateOutcome.cancelled));
        await tester.pumpAndSettle();

        await _pressCtrlComma(tester);
        expect(find.byType(SettingsScreen), findsOneWidget);
        await _pressCtrlComma(tester);
        expect(find.byType(SettingsScreen), findsOneWidget);
        report.pass('AM-4');
      },
    );
  });

  group('track selection generation ownership', () {
    test(
      'AM-5 an audio picker captured on A cannot apply to B after auto-advance',
      () async {
        final harness = await Beta2TrackSelectionHarness.create();
        addTearDown(harness.dispose);
        final request = await harness.controller.audioPickerRequest();
        expect(request, isNotNull);
        expect(request!.loadGeneration, harness.playback.loadGeneration);

        harness.advanceToB();
        await harness.controller.selectAudioTrackFromPicker(
          request.tracks.last,
          loadGeneration: request.loadGeneration,
        );

        expect(harness.player.audioTrackCalls, isEmpty);
        expect(harness.messages, isEmpty);
        report.pass('AM-5');
      },
    );

    test('AM-6 audio selection aborts if auto-advance happens during the mix '
        'disable await', () async {
      final harness = await Beta2TrackSelectionHarness.create();
      addTearDown(harness.dispose);
      harness.state.mixActive = true;
      harness.player.gatedProperty = 'lavfi-complex';
      harness.player.propertyStarted = Completer<void>();
      harness.player.propertyGate = Completer<void>();
      final request = await harness.controller.audioPickerRequest();
      expect(request, isNotNull);

      final selection = harness.controller.selectAudioTrackFromPicker(
        request!.tracks.last,
        loadGeneration: request.loadGeneration,
      );
      await harness.player.propertyStarted!.future;
      harness.advanceToB();
      harness.player.propertyGate!.complete();
      await selection;

      expect(harness.player.audioTrackCalls, isEmpty);
      expect(harness.messages, isEmpty);
      report.pass('AM-6');
    });

    test('AM-18 a same-file reopen during the intentional mix reload cannot '
        'adopt the newer generation', () async {
      final harness = await Beta2TrackSelectionHarness.create();
      addTearDown(harness.dispose);
      harness.state.mixActive = true;
      harness.reloadCreatesGeneration = true;
      harness.reloadStarted = Completer<void>();
      harness.reloadGate = Completer<void>();
      final request = await harness.controller.audioPickerRequest();
      expect(request, isNotNull);

      final selection = harness.controller.selectAudioTrackFromPicker(
        request!.tracks.last,
        loadGeneration: request.loadGeneration,
      );
      await harness.reloadStarted!.future;
      harness.beginSameFileReopen();
      harness.reloadGate!.complete();
      await selection;

      expect(harness.player.audioTrackCalls, isEmpty);
      expect(harness.messages, isEmpty);

      // A clean intentional reload still applies the selection.
      final positive = await Beta2TrackSelectionHarness.create();
      addTearDown(positive.dispose);
      positive.state.mixActive = true;
      positive.reloadCreatesGeneration = true;
      positive.reloadStarted = Completer<void>();
      positive.reloadGate = Completer<void>();
      final positiveRequest = await positive.controller.audioPickerRequest();
      expect(positiveRequest, isNotNull);
      final positiveSelection = positive.controller.selectAudioTrackFromPicker(
        positiveRequest!.tracks.last,
        loadGeneration: positiveRequest.loadGeneration,
      );
      await positive.reloadStarted!.future;
      positive.reloadGate!.complete();
      await positiveSelection;

      expect(positive.player.audioTrackCalls, hasLength(1));
      report.pass('AM-18');
    });

    test(
      'AM-19 external attachment is serialized with source loads and a newer '
      'queued source prevents the attachment',
      () async {
        final harness = await Beta2TrackSelectionHarness.create();
        addTearDown(harness.dispose);
        harness.pickers.audioPath = '/media/external-audio.m4a';
        harness.player.externalAudioStarted = Completer<void>();
        harness.player.externalAudioGate = Completer<void>();

        final attachment = harness.controller.pickExternalAudio();
        await harness.player.externalAudioStarted!.future;
        final sourceStarted = Completer<void>();
        unawaited(
          harness.playback.loadQueue.enqueue(() async {
            sourceStarted.complete();
            harness.advanceToB();
          }),
        );
        await _drain();
        final sourceStartedDuringAttachment = sourceStarted.isCompleted;
        harness.player.externalAudioGate!.complete();
        await attachment;
        await sourceStarted.future;

        expect(sourceStartedDuringAttachment, isFalse);
        expect(harness.player.commandCalls, hasLength(1));

        final behind = await Beta2TrackSelectionHarness.create();
        addTearDown(behind.dispose);
        behind.pickers.audioPath = '/media/external-audio.m4a';
        behind.player.externalAudioStarted = Completer<void>();
        behind.captureBookmarkStarted = Completer<void>();
        final sourceGate = Completer<void>();
        final newerSourceStarted = Completer<void>();
        unawaited(
          behind.playback.loadQueue.enqueue(() async {
            newerSourceStarted.complete();
            await sourceGate.future;
            behind.advanceToB();
          }),
        );
        await newerSourceStarted.future;

        final queuedAttachment = behind.controller.pickExternalAudio();
        await behind.captureBookmarkStarted!.future;
        await _drain();
        final attachmentStartedBeforeSource =
            behind.player.externalAudioStarted!.isCompleted;
        sourceGate.complete();
        await queuedAttachment;
        await _drain();

        expect(attachmentStartedBeforeSource, isFalse);
        expect(behind.player.commandCalls, isEmpty);
        report.pass('AM-19');
      },
    );

    test('AM-7 a disposed audio picker selection is ignored', () async {
      final harness = await Beta2TrackSelectionHarness.create();
      addTearDown(harness.dispose);
      final request = await harness.controller.audioPickerRequest();
      expect(request, isNotNull);

      harness.disposed = true;
      await harness.controller.selectAudioTrackFromPicker(
        request!.tracks.last,
        loadGeneration: request.loadGeneration,
      );

      expect(harness.player.audioTrackCalls, isEmpty);
      expect(harness.messages, isEmpty);
      report.pass('AM-7');
    });

    test(
      'AM-8 a subtitle picker captured on A cannot change B visibility',
      () async {
        final harness = await Beta2TrackSelectionHarness.create();
        addTearDown(harness.dispose);
        harness.state.subtitlesVisible = false;
        final request = await harness.controller.subtitlePickerRequest();
        expect(request, isNotNull);

        harness.advanceToB();
        await harness.controller.selectSubtitleTrackFromPicker(
          request!.tracks.last,
          loadGeneration: request.loadGeneration,
        );

        expect(harness.player.subtitleTrackCalls, isEmpty);
        expect(harness.state.subtitlesVisible, isFalse);
        report.pass('AM-8');
      },
    );

    test('AM-9 a chapter picker captured on A cannot seek B', () async {
      final harness = await Beta2TrackSelectionHarness.create();
      addTearDown(harness.dispose);
      final request = await harness.controller.chapterPickerRequest();
      expect(request, isNotNull);
      expect(request!.chapters, hasLength(2));

      harness.advanceToB();
      await harness.controller.jumpToChapter(
        request.chapters.last.index,
        loadGeneration: request.loadGeneration,
      );

      expect(harness.player.properties['chapter'], isNull);
      report.pass('AM-9');
    });

    test(
      'AM-10 an external audio file picked for A is not added to B',
      () async {
        final harness = await Beta2TrackSelectionHarness.create();
        addTearDown(harness.dispose);
        harness.pickers.audioPath = '/media/external-audio.m4a';
        harness.pickers.audioStarted = Completer<void>();
        harness.pickers.audioGate = Completer<void>();

        final pick = harness.controller.pickExternalAudio();
        await harness.pickers.audioStarted!.future;
        harness.advanceToB();
        harness.pickers.audioGate!.complete();
        await pick;

        expect(harness.player.commandCalls, isEmpty);
        expect(harness.bookmarks, isEmpty);
        expect(harness.messages, isEmpty);
        report.pass('AM-10');
      },
    );

    test(
      'AM-11 external audio validation runs again after bookmark capture',
      () async {
        final harness = await Beta2TrackSelectionHarness.create();
        addTearDown(harness.dispose);
        harness.pickers.audioPath = '/media/external-audio.m4a';
        harness.captureBookmarkStarted = Completer<void>();
        harness.captureBookmarkGate = Completer<void>();

        final pick = harness.controller.pickExternalAudio();
        await harness.captureBookmarkStarted!.future;
        harness.advanceToB();
        harness.captureBookmarkGate!.complete();
        await pick;

        expect(harness.player.commandCalls, isEmpty);
        expect(harness.messages, isEmpty);
        report.pass('AM-11');
      },
    );

    test(
      'AM-12 an external subtitle file picked for A is not added to B',
      () async {
        final harness = await Beta2TrackSelectionHarness.create();
        addTearDown(harness.dispose);
        harness.pickers.subtitlePath = '/media/external-subtitle.srt';
        harness.pickers.subtitleStarted = Completer<void>();
        harness.pickers.subtitleGate = Completer<void>();

        final pick = harness.controller.pickExternalSubtitle();
        await harness.pickers.subtitleStarted!.future;
        harness.advanceToB();
        harness.pickers.subtitleGate!.complete();
        await pick;

        expect(harness.player.commandCalls, isEmpty);
        expect(harness.bookmarks, isEmpty);
        expect(harness.messages, isEmpty);
        report.pass('AM-12');
      },
    );

    test('AM-13 a current-generation audio selection still applies', () async {
      final harness = await Beta2TrackSelectionHarness.create();
      addTearDown(harness.dispose);
      final request = await harness.controller.audioPickerRequest();
      expect(request, isNotNull);

      await harness.controller.selectAudioTrackFromPicker(
        request!.tracks.last,
        loadGeneration: request.loadGeneration,
      );

      expect(harness.player.audioTrackCalls, hasLength(1));
      expect(harness.player.audioTrackCalls.single.id, '2');
      report.pass('AM-13');
    });

    test('AM-14 a current-generation chapter selection still seeks', () async {
      final harness = await Beta2TrackSelectionHarness.create();
      addTearDown(harness.dispose);
      final request = await harness.controller.chapterPickerRequest();
      expect(request, isNotNull);

      await harness.controller.jumpToChapter(
        request!.chapters.last.index,
        loadGeneration: request.loadGeneration,
      );

      expect(harness.player.properties['chapter'], '1');
      report.pass('AM-14');
    });

    test(
      'AM-15 a current-generation external audio file still loads once',
      () async {
        final harness = await Beta2TrackSelectionHarness.create();
        addTearDown(harness.dispose);
        harness.pickers.audioPath = '/media/external-audio.m4a';

        await harness.controller.pickExternalAudio();

        expect(harness.player.commandCalls, [
          ['audio-add', '/media/external-audio.m4a', 'select'],
        ]);
        expect(harness.osdMessages, isNotEmpty);
        report.pass('AM-15');
      },
    );
  });

  group('settings reset failure ownership', () {
    testWidgets(
      'AM-16 reset failure shows a failure message, keeps shell lists, and '
      'does not announce success',
      (tester) async {
        final jumpCalls = _captureJumpList();
        final tmp = Directory.systemTemp.createTempSync('beta2_reset_fail_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final logPath = p.join(tmp.path, ErrorLogStore.fileName);
        File(logPath).writeAsStringSync('stored error\n');
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = _ThrowingResetSettings(prefs);
        addTearDown(settings.dispose);
        settings.addRecentFile('/m/a.mp3');
        final debugLog = DebugLogService(
          isEnabled: () => true,
          errorStore: ErrorLogStore(logPath),
        );

        await _pumpSettings(tester, settings, debugLog);
        await _resetSettings(tester);

        expect(find.text(_l10n.snackSettingsResetFailed), findsOneWidget);
        expect(find.text(_l10n.snackSettingsReset), findsNothing);
        expect(jumpCalls, isEmpty);
        expect(File(logPath).existsSync(), isTrue);
        expect(settings.recentFiles, contains('/m/a.mp3'));
        report.pass('AM-16');
      },
    );

    testWidgets(
      'AM-17 a successful reset still clears shell lists and announces once',
      (tester) async {
        final jumpCalls = _captureJumpList();
        final tmp = Directory.systemTemp.createTempSync('beta2_reset_ok_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final logPath = p.join(tmp.path, ErrorLogStore.fileName);
        File(logPath).writeAsStringSync('stored error\n');
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = SettingsService(prefs);
        addTearDown(settings.dispose);
        settings.addRecentFile('/m/a.mp3');
        final debugLog = DebugLogService(
          isEnabled: () => true,
          errorStore: ErrorLogStore(logPath),
        );

        await _pumpSettings(tester, settings, debugLog);
        await _resetSettings(tester);

        expect(find.text(_l10n.snackSettingsReset), findsOneWidget);
        expect(find.text(_l10n.snackSettingsResetFailed), findsNothing);
        expect(jumpCalls, hasLength(1));
        expect(jumpCalls.single, isEmpty);
        expect(File(logPath).existsSync(), isFalse);
        report.pass('AM-17');
      },
    );
  });
}
