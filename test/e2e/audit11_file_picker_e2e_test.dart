import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/playback/file_picker_path.dart';
import 'package:dacx/screens/settings_screen.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/open_file_bridge.dart';
import 'package:dacx/theme/window_visuals.dart';

import '../support/audit11_report.dart';
import '../support/player_screen_harness.dart';

const _pickersPath = 'lib/screens/player/player_file_pickers.dart';
const _settingsPath = 'lib/screens/settings_screen.dart';
const _openFolderKey = Key('open-folder-transport-button');

/// Source text of the call that starts with [marker], up to its closing paren.
String? _callArguments(String source, String marker) {
  final start = source.indexOf(marker);
  if (start < 0) return null;
  var depth = 1;
  for (var i = start + marker.length; i < source.length; i++) {
    final unit = source[i];
    if (unit == '(') depth++;
    if (unit == ')') depth--;
    if (depth == 0) return source.substring(start + marker.length, i);
  }
  return null;
}

final class _FolderPicker extends FilePickerPlatform {
  _FolderPicker(this.folder);

  final String folder;
  int calls = 0;

  // The platform default pickDirectory() calls this and wraps the path in a
  // directory Uri, so the app sees the same shape a real dialog produces.
  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    calls++;
    return folder;
  }
}

Directory _makeTempDir() {
  final dir = Directory.systemTemp.createTempSync('dacx_a11_fp_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

Future<HeadlessPlayerService> _pumpPlayer(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  final service = HeadlessPlayerService();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: service,
      headlessMediaSurface: true,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  return service;
}

Future<void> _realIoDelay(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 16 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit11Report(
    'file-picker',
    expectedIds: [for (var i = 1; i <= 7; i++) 'M7.$i'],
  );
  tearDownAll(report.write);

  const packageInfoChannel = MethodChannel(
    'dev.fluttercommunity.plus/package_info',
  );

  setUp(() {
    PlayerScreenHarness.installChannelMocks();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel(OpenFileBridge.eventChannelName),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(
      packageInfoChannel,
      (call) async => <String, dynamic>{
        'appName': 'Dacx',
        'packageName': 'run.rosie.dacx',
        'version': '1.0.0',
        'buildNumber': '1',
        'buildSignature': '',
      },
    );
  });
  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel(OpenFileBridge.eventChannelName),
      null,
    );
    messenger.setMockMethodCallHandler(packageInfoChannel, null);
    PlayerScreenHarness.uninstallChannelMocks();
  });

  group('Finding 7: directory URI conversion', () {
    test('M7.1 a folder URI keeps no trailing separator and a root stays', () {
      expect(
        FilePickerPath.fromDirectoryUri(Uri.parse('file:///Users/x/Music/')),
        '/Users/x/Music',
      );
      expect(
        FilePickerPath.fromDirectoryUri(
          Uri.directory('/Users/x/Music', windows: false),
        ),
        '/Users/x/Music',
      );
      expect(FilePickerPath.fromDirectoryUri(Uri.parse('file:///')), '/');
      report.pass('M7.1');
    });

    test(
      'M7.2 Windows drive and UNC folders decode with Windows separators',
      () {
        expect(
          FilePickerPath.fromDirectoryUri(Uri.parse('file:///C:/')),
          r'C:\',
        );
        expect(
          FilePickerPath.fromDirectoryUri(
            Uri.parse('file:///C:/Users/x/Music/'),
          ),
          r'C:\Users\x\Music',
        );
        expect(
          FilePickerPath.fromDirectoryUri(Uri.parse('file:///D:/Music%20Box/')),
          r'D:\Music Box',
        );
        expect(
          FilePickerPath.fromDirectoryUri(
            Uri.directory(r'C:\Music\Box', windows: true),
          ),
          r'C:\Music\Box',
        );
        expect(
          FilePickerPath.fromDirectoryUri(
            Uri.parse('file://server/share/dir/'),
          ),
          r'\\server\share\dir',
        );
        report.pass('M7.2');
      },
    );

    test('M7.3 schemeless folder URIs round-trip and decode escapes', () {
      const unc = r'\\server\share\dir';
      expect(
        FilePickerPath.fromDirectoryUri(Uri.directory(unc, windows: false)),
        unc,
      );
      expect(
        FilePickerPath.fromDirectoryUri(
          Uri.parse('/Users/x/My%20Music%20%25/'),
        ),
        '/Users/x/My Music %',
      );
      expect(
        FilePickerPath.fromDirectoryUri(
          Uri.directory('/Users/x/My Music %', windows: false),
        ),
        '/Users/x/My Music %',
      );
      report.pass('M7.3');
    });

    test('M7.4 null, an empty path and non-file schemes give null', () {
      expect(FilePickerPath.fromDirectoryUri(null), isNull);
      expect(FilePickerPath.fromDirectoryUri(Uri.parse('')), isNull);
      expect(FilePickerPath.fromDirectoryUri(Uri()), isNull);
      expect(
        FilePickerPath.fromDirectoryUri(
          Uri.parse(
            'content://com.android.externalstorage.documents/tree/primary%3AMusic',
          ),
        ),
        isNull,
      );
      expect(
        FilePickerPath.fromDirectoryUri(Uri.parse('https://example.com/a/')),
        isNull,
      );
      expect(FilePickerPath.fromDirectoryUri(Uri.parse(r'C:\Music')), isNull);
      report.pass('M7.4');
    });
  });

  group('Finding 7: picker call sites', () {
    test('M7.5 pickers use pickDirectory and saveFile has no no-op args', () {
      for (final path in const [_pickersPath, _settingsPath]) {
        final source = File(path).readAsStringSync();
        expect(source, isNot(contains('getDirectoryPath(')), reason: path);
        expect(source, contains('FilePicker.pickDirectory('), reason: path);
      }
      final pickers = File(_pickersPath).readAsStringSync();
      final saveArgs = _callArguments(pickers, 'FilePicker.saveFile(');
      expect(saveArgs, isNotNull);
      expect(saveArgs, isNot(contains('type:')));
      expect(saveArgs, isNot(contains('allowedExtensions:')));
      report.pass('M7.5');
    });

    testWidgets('M7.6 Open Folder asks the picker once and opens its folder', (
      tester,
    ) async {
      final dir = _makeTempDir();
      File(p.join(dir.path, 'track.mp3')).writeAsBytesSync(const []);
      final picker = _FolderPicker(dir.path);
      FilePickerPlatform.instance = picker;
      final player = await _pumpPlayer(tester);

      await tester.tap(find.byKey(_openFolderKey));
      await tester.pump();
      await _realIoDelay(tester, () => player.openCalls.isNotEmpty);

      expect(picker.calls, 1);
      expect(player.openCalls.map((c) => c.path).toList(), [
        p.join(dir.path, 'track.mp3'),
      ]);
      report.pass('M7.6');
    });

    testWidgets('M7.7 the screenshot folder stores the picked path', (
      tester,
    ) async {
      final dir = _makeTempDir();
      final picker = _FolderPicker(dir.path);
      FilePickerPlatform.instance = picker;
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final services = await PlayerScreenHarness.createServices();
      final scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            colorScheme: scheme,
            useMaterial3: true,
            extensions: [
              WindowVisuals.fromScheme(
                scheme,
                blurEnabled: false,
                blurStrength: 0,
              ),
            ],
          ),
          home: SettingsScreen(
            settings: services.settings,
            debugLog: services.debugLog,
            updateService: services.updates,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chooser = find.widgetWithText(TextButton, 'Choose folder…');
      await tester.scrollUntilVisible(chooser, 300);
      await tester.tap(chooser);
      await tester.pumpAndSettle();

      expect(picker.calls, 1);
      expect(services.settings.screenshotDir, dir.path);
      expect(services.settings.screenshotDir, isNot(endsWith(p.separator)));
      report.pass('M7.7');
    });
  });
}
