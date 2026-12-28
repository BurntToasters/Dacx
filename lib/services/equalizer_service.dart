import '../services/settings_service.dart';

class EqPreset {
  const EqPreset(this.id, this.gains);
  final String id;
  final List<double> gains;
}

const List<EqPreset> kEqPresets = [
  EqPreset('flat', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
  EqPreset('bass_boost', [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
  EqPreset('bass_reduce', [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
  EqPreset('treble_boost', [0, 0, 0, 0, 0, 1, 3, 5, 6, 7]),
  EqPreset('vocal', [-2, -2, -1, 1, 4, 4, 3, 1, 0, -1]),
  EqPreset('rock', [4, 3, -1, -2, -1, 1, 3, 4, 5, 5]),
  EqPreset('electronic', [4, 3, 0, -2, -2, 0, 1, 2, 4, 5]),
  EqPreset('acoustic', [3, 3, 2, 1, 2, 2, 3, 3, 3, 2]),
  EqPreset('loudness', [5, 4, 0, 0, -2, 0, -1, 4, 5, 4]),
  EqPreset('classical', [3, 2, 1, 0, 0, 0, -2, -3, -3, -4]),
];

class EqualizerService {
  /// Builds an mpv `--af` chain string from band gains.
  /// Uses a chain of `equalizer` filters at the predefined center frequencies.
  static String buildAfChain(List<double> gains) {
    final filters = <String>[];
    for (
      var i = 0;
      i < gains.length && i < SettingsService.eqBandFrequencies.length;
      i++
    ) {
      final g = gains[i].clamp(-12.0, 12.0);
      if (g.abs() < 0.05) continue;
      final f = SettingsService.eqBandFrequencies[i];
      filters.add(
        'lavfi=[equalizer=f=$f:width_type=o:width=2:g=${g.toStringAsFixed(2)}]',
      );
    }
    return filters.join(',');
  }

  static EqPreset? presetById(String id) {
    for (final p in kEqPresets) {
      if (p.id == id) return p;
    }
    return null;
  }
}
