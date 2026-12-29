import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/equalizer_service.dart';
import '../services/settings_service.dart';
import 'dialog_sizing.dart';

Future<void> showEqualizerDialog({
  required BuildContext context,
  required SettingsService settings,
  required Future<void> Function() onApply,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setLocal) {
          final l10n = AppLocalizations.of(ctx);
          final bands = List<double>.from(settings.eqBands);
          return AlertDialog(
            insetPadding: EdgeInsets.symmetric(
              horizontal: 40,
              vertical: MediaQuery.sizeOf(ctx).height < 420 ? 12 : 24,
            ),
            title: Text(l10n.dialogEqualizerTitle),
            content: SizedBox(
              width: dialogWidth(ctx, 480),
              child: LayoutBuilder(
                builder: (_, constraints) {
                  final textScale = MediaQuery.textScalerOf(ctx).scale(1);
                  final bandHeight = _bandAreaHeight(
                    constraints.maxHeight,
                    textScale,
                  );
                  return SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Text(l10n.dialogEqualizerEnable),
                            const Spacer(),
                            Switch(
                              value: settings.eqEnabled,
                              onChanged: (v) {
                                settings.eqEnabled = v;
                                unawaited(onApply());
                                setLocal(() {});
                              },
                            ),
                          ],
                        ),
                        DropdownButton<String>(
                          value: settings.eqPreset,
                          isExpanded: true,
                          onChanged: (id) {
                            if (id == null) return;
                            final preset = EqualizerService.presetById(id);
                            if (preset == null) return;
                            settings.eqPreset = id;
                            settings.eqBands = preset.gains;
                            unawaited(onApply());
                            setLocal(() {});
                          },
                          items: [
                            ...kEqPresets.map(
                              (p) => DropdownMenuItem(
                                value: p.id,
                                child: Text(eqPresetLabel(l10n, p.id)),
                              ),
                            ),
                            if (EqualizerService.presetById(
                                  settings.eqPreset,
                                ) ==
                                null)
                              DropdownMenuItem(
                                value: settings.eqPreset,
                                child: Text(
                                  eqPresetLabel(l10n, settings.eqPreset),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: bandHeight,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: List.generate(SettingsService.eqBandCount, (
                              i,
                            ) {
                              final freq = SettingsService.eqBandFrequencies[i];
                              final label = freq < 1000
                                  ? '$freq'
                                  : '${(freq / 1000).toStringAsFixed(freq % 1000 == 0 ? 0 : 1)}k';
                              final spokenBand = freq < 1000
                                  ? '$freq Hz'
                                  : '${(freq / 1000).toStringAsFixed(freq % 1000 == 0 ? 0 : 1)} kHz';
                              void setBand(double v) {
                                bands[i] = v.clamp(-12.0, 12.0).toDouble();
                                settings.eqBands = bands;
                                settings.eqPreset = 'custom';
                                unawaited(onApply());
                                setLocal(() {});
                              }

                              // One slider step (24 dB over 48 divisions) either way.
                              final stepUp = (bands[i] + 0.5)
                                  .clamp(-12.0, 12.0)
                                  .toDouble();
                              final stepDown = (bands[i] - 0.5)
                                  .clamp(-12.0, 12.0)
                                  .toDouble();

                              return Expanded(
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: RotatedBox(
                                        quarterTurns: 3,
                                        child: Semantics(
                                          slider: true,
                                          label: l10n.eqBandLabel(spokenBand),
                                          value: l10n.eqBandValue(
                                            _formatEqGain(bands[i]),
                                          ),
                                          increasedValue: l10n.eqBandValue(
                                            _formatEqGain(stepUp),
                                          ),
                                          decreasedValue: l10n.eqBandValue(
                                            _formatEqGain(stepDown),
                                          ),
                                          excludeSemantics: true,
                                          onIncrease: () => setBand(stepUp),
                                          onDecrease: () => setBand(stepDown),
                                          child: Slider(
                                            min: -12,
                                            max: 12,
                                            divisions: 48,
                                            value: bands[i],
                                            onChanged: setBand,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Text(
                                      label,
                                      style: Theme.of(ctx).textTheme.bodySmall,
                                    ),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        l10n.eqGainDb(_shortEqGain(bands[i])),
                                        style: Theme.of(ctx)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  settings.eqBands = List<double>.filled(
                    SettingsService.eqBandCount,
                    0,
                  );
                  settings.eqPreset = 'flat';
                  unawaited(onApply());
                  setLocal(() {});
                },
                child: Text(l10n.actionReset),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(l10n.actionClose),
              ),
            ],
          );
        },
      );
    },
  );
}

/// Space for the band sliders: what is left after the controls, 120 to 220
/// at the normal text size and proportionally more when text is scaled up.
double _bandAreaHeight(double available, double textScale) {
  final minHeight = 120.0 * textScale;
  final maxHeight = 220.0 * textScale;
  return math.max(
    minHeight,
    math.min(maxHeight, available - _eqControlsHeight),
  );
}

/// Enable row, preset dropdown and the gap above the bands.
const double _eqControlsHeight = 108;

/// Gain for screen readers: one decimal and an explicit sign, e.g. +3.0.
String _formatEqGain(double gain) {
  final rounded = double.parse(gain.toStringAsFixed(1));
  final shown = rounded == 0 ? 0.0 : rounded;
  final sign = shown > 0 ? '+' : '';
  return '$sign${shown.toStringAsFixed(1)}';
}

/// Gain for the band label: a decimal only for half steps, e.g. 3 or -0.5.
String _shortEqGain(double gain) {
  final rounded = double.parse(gain.toStringAsFixed(1));
  if (rounded == rounded.roundToDouble()) return '${rounded.round()}';
  return rounded.toStringAsFixed(1);
}

String eqPresetLabel(AppLocalizations l10n, String id) {
  return switch (id) {
    'flat' => l10n.eqPresetFlat,
    'bass_boost' => l10n.eqPresetBassBoost,
    'bass_reduce' => l10n.eqPresetBassReduce,
    'treble_boost' => l10n.eqPresetTrebleBoost,
    'vocal' => l10n.eqPresetVocal,
    'rock' => l10n.eqPresetRock,
    'electronic' => l10n.eqPresetElectronic,
    'acoustic' => l10n.eqPresetAcoustic,
    'loudness' => l10n.eqPresetLoudness,
    'classical' => l10n.eqPresetClassical,
    _ => l10n.eqPresetCustom,
  };
}
