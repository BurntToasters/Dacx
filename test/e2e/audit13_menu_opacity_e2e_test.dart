import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/main.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/update_service.dart';
import 'package:dacx/theme/window_visuals.dart';

import '../support/audit13_report.dart';

final report = Audit13Report(
  'menu-opacity',
  expectedIds: const ['M15.1', 'M15.2', 'M15.3'],
);

const _channels = [
  'window_manager',
  'com.alexmercerind/flutter_acrylic',
  'macos_window_utils/window_manipulator',
  'run.rosie.dacx/window/methods',
];
const _boundary = Key('menu-opacity-boundary');

/// Left half black, right half white. An opaque menu has one color over both.
Widget _home(BuildContext context, SettingsService settings) => Material(
  child: Stack(
    children: [
      const Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: ColoredBox(color: Colors.black)),
          Expanded(child: ColoredBox(color: Colors.white)),
        ],
      ),
      Center(
        child: SizedBox(
          width: 400,
          child: DropdownButton<int>(
            key: const Key('dropdown'),
            isExpanded: true,
            value: 1,
            items: const [
              DropdownMenuItem(value: 1, child: SizedBox(key: Key('item-1'))),
              DropdownMenuItem(value: 2, child: SizedBox()),
              DropdownMenuItem(value: 3, child: SizedBox(key: Key('item-3'))),
            ],
            onChanged: (_) {},
          ),
        ),
      ),
      Align(
        alignment: const Alignment(-0.3, -0.8),
        child: PopupMenuButton<int>(
          key: const Key('popup'),
          constraints: const BoxConstraints.tightFor(width: 400),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 1, child: SizedBox()),
            PopupMenuItem(value: 2, child: SizedBox(key: Key('popup-2'))),
          ],
        ),
      ),
    ],
  ),
);

Future<void> _start(WidgetTester tester, Map<String, Object> prefs) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'settings_schema_version': SettingsService.currentSchemaVersion,
    ...prefs,
  });
  final settings = SettingsService(await SharedPreferences.getInstance());
  final debugLog = DebugLogService(isEnabled: () => false);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _boundary,
      child: DacxApp(
        key: UniqueKey(),
        settings: settings,
        debugLog: debugLog,
        updateService: UpdateService(debugLog: debugLog),
        shouldWarnForInstallLocation: () => false,
        homeBuilder: _home,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Colors 60 px left and right of the window's center line at [y].
Future<(Color, Color)> _colorsAt(WidgetTester tester, double y) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  late ByteData data;
  late int width;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    width = image.width;
    data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  });
  Color at(int x) {
    final offset = (y.round() * width + x) * 4;
    return Color.fromARGB(
      data.getUint8(offset + 3),
      data.getUint8(offset),
      data.getUint8(offset + 1),
      data.getUint8(offset + 2),
    );
  }

  return (at(width ~/ 2 - 60), at(width ~/ 2 + 60));
}

Future<(Color, Color)> _openMenu(
  WidgetTester tester,
  String button,
  String item,
) async {
  await tester.tap(find.byKey(Key(button)));
  await tester.pumpAndSettle();
  final colors = await _colorsAt(
    tester,
    tester.getCenter(find.byKey(Key(item)).last).dy,
  );
  await tester.tapAt(const Offset(5, 5));
  await tester.pumpAndSettle();
  return colors;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  setUp(() {
    for (final name in _channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (call) async {
            return call.method == 'isVisible' ? true : null;
          });
    }
  });
  tearDown(() {
    for (final name in _channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), null);
    }
  });

  testWidgets('M15.1 M15.2 nothing shows through menus with blur on', (
    tester,
  ) async {
    for (final (strength, opacity) in [(0.55, 1.0), (1.0, 0.55)]) {
      await _start(tester, {
        'window_blur_enabled': true,
        'window_blur_strength': strength,
        'window_opacity': opacity,
        // Linux has blur only as an experimental feature.
        'experimental_features_enabled': true,
        'linux_compositor_blur_experimental': true,
      });
      expect(
        tester.element(find.byKey(const Key('dropdown'))).windowVisuals,
        isA<WindowVisuals>().having((v) => v.blurEnabled, 'blur', isTrue),
      );
      final (left, right) = await _openMenu(tester, 'dropdown', 'item-3');
      expect(left, right, reason: 'dropdown, blur $strength/$opacity');
      final (popupLeft, popupRight) = await _openMenu(
        tester,
        'popup',
        'popup-2',
      );
      expect(popupLeft, popupRight, reason: 'popup, blur $strength/$opacity');
    }
    report
      ..pass('M15.1')
      ..pass('M15.2');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('M15.3 menus keep the panel color with blur off', (tester) async {
    await _start(tester, const {});
    final panel = tester
        .element(find.byKey(const Key('dropdown')))
        .windowVisuals
        .panelTopColor;
    for (final (button, item) in [
      ('dropdown', 'item-3'),
      ('popup', 'popup-2'),
    ]) {
      final (left, right) = await _openMenu(tester, button, item);
      expect(left.toARGB32(), panel.toARGB32(), reason: button);
      expect(right.toARGB32(), panel.toARGB32(), reason: button);
    }
    report.pass('M15.3');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}
