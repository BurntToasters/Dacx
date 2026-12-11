import 'package:shared_preferences/shared_preferences.dart';

/// Typed reads that treat a stored value of the wrong type as absent.
///
/// The typed getters on [SharedPreferences] throw when a value has another
/// type; a hand-edited or foreign file must not crash the app.
extension SafePrefs on SharedPreferences {
  bool? boolOrNull(String key) {
    final value = get(key);
    return value is bool ? value : null;
  }

  int? intOrNull(String key) {
    final value = get(key);
    return value is int ? value : null;
  }

  double? doubleOrNull(String key) {
    final value = get(key);
    return value is num ? value.toDouble() : null;
  }

  String? stringOrNull(String key) {
    final value = get(key);
    return value is String ? value : null;
  }

  List<String>? stringListOrNull(String key) {
    final value = get(key);
    if (value is! List) return null;
    if (!value.every((element) => element is String)) return null;
    return value.cast<String>().toList(growable: false);
  }
}
