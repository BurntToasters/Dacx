import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/widgets/equalizer_dialog.dart';

import '../support/audit10_report.dart';

final report = Audit10Report(
  'equalizer',
  expectedIds: const ['M7.1', 'M7.2', 'M7.3', 'M7.4'],
);

const _bandCount = SettingsService.eqBandCount;

/// Band names as the dialog passes them to `eqBandLabel`.
String _bandName(int freq) =>
    freq < 1000 ? '$freq Hz' : '${(freq / 1000).toStringAsFixed(0)} kHz';

Future<SettingsService> _pump(
  WidgetTester tester, {
  List<double>? bands,
}) async {
  tester.view.physicalSize = const Size(1000, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({
    if (bands != null) 'eq_bands': jsonEncode(bands),
  });
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsService(prefs);
  addTearDown(settings.dispose);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showEqualizerDialog(
              context: context,
              settings: settings,
              onApply: () async {},
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return settings;
}

AppLocalizations _l10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(AlertDialog)));

void main() {
  tearDownAll(report.write);

  testWidgets('M7.1 every band slider has a label naming its frequency', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);
    final l10n = _l10n(tester);
    for (final freq in SettingsService.eqBandFrequencies) {
      expect(
        find.bySemanticsLabel(l10n.eqBandLabel(_bandName(freq))),
        findsOneWidget,
        reason: 'missing label for $freq',
      );
    }
    expect(tester.takeException(), isNull);
    handle.dispose();
    report.pass('M7.1');
  });

  testWidgets('M7.2 slider value is the gain in dB with a sign', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, bands: const [3, -6, 0, 0, 0, 0, 0, 0, 0, 12]);
    final l10n = _l10n(tester);
    final expected = [
      '+3.0',
      '-6.0',
      '0.0',
      '0.0',
      '0.0',
      '0.0',
      '0.0',
      '0.0',
      '0.0',
      '+12.0',
    ];
    for (var i = 0; i < _bandCount; i++) {
      final node = tester.getSemantics(
        find.bySemanticsLabel(
          l10n.eqBandLabel(_bandName(SettingsService.eqBandFrequencies[i])),
        ),
      );
      expect(node.value, l10n.eqBandValue(expected[i]), reason: 'band $i');
    }
    handle.dispose();
    report.pass('M7.2');
  });

  testWidgets('M7.3 band labels are unique', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);
    final l10n = _l10n(tester);
    final labels = {
      for (final freq in SettingsService.eqBandFrequencies)
        l10n.eqBandLabel(_bandName(freq)),
    };
    expect(labels.length, _bandCount);
    handle.dispose();
    report.pass('M7.3');
  });

  testWidgets('M7.4 range, divisions and the custom switch are unchanged', (
    tester,
  ) async {
    final settings = await _pump(tester);
    final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
    expect(sliders.length, _bandCount);
    for (final slider in sliders) {
      expect(slider.min, -12);
      expect(slider.max, 12);
      expect(slider.divisions, 48);
    }

    settings.eqPreset = 'bass_boost';
    await tester.drag(find.byType(Slider).at(5), const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(settings.eqPreset, 'custom');
    expect(settings.eqBands[5], isNot(0));
    expect(tester.takeException(), isNull);
    // Flush the debounced preference write.
    await tester.pump(const Duration(seconds: 1));
    report.pass('M7.4');
  });
}
