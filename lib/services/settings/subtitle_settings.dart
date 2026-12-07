part of '../settings_service.dart';

mixin _SubtitleSettings on _SettingsHost {
  int get subtitleFontSize =>
      (_readInt(_kSubtitleFontSize) ?? SettingsService.subtitleFontSizeDefault)
          .clamp(24, 72);

  set subtitleFontSize(int value) {
    _commitDeferred(_kSubtitleFontSize, subtitleFontSize, value.clamp(24, 72));
  }

  int get subtitlePosition {
    final value = _readInt(_kSubtitlePosition);
    if (value == null || value < 0 || value > 100 || value % 5 != 0) {
      return SettingsService.subtitlePositionDefault;
    }
    return value;
  }

  set subtitlePosition(int value) {
    _commitDeferred(
      _kSubtitlePosition,
      subtitlePosition,
      (value / 5).round().clamp(0, 20) * 5,
    );
  }

  double get subtitleOutlineSize {
    final value = _readDouble(_kSubtitleOutlineSize);
    if (value == null || !value.isFinite || value < 0 || value > 4) {
      return SettingsService.subtitleOutlineSizeDefault;
    }
    final quarters = value * 4;
    if (quarters.roundToDouble() != quarters) {
      return SettingsService.subtitleOutlineSizeDefault;
    }
    return value;
  }

  set subtitleOutlineSize(double value) {
    if (!value.isFinite) return;
    _commitDeferred(
      _kSubtitleOutlineSize,
      subtitleOutlineSize,
      ((value * 4).round().clamp(0, 16) / 4),
    );
  }

  String get subtitleTextColor => _safeColorPreference(
    _readString(_kSubtitleTextColor),
    SettingsService.subtitleTextColorDefault,
  );

  set subtitleTextColor(String value) {
    if (!_isHexColor(value)) return;
    _commitDeferred(
      _kSubtitleTextColor,
      subtitleTextColor,
      value.toUpperCase(),
    );
  }

  String get subtitleOutlineColor => _safeColorPreference(
    _readString(_kSubtitleOutlineColor),
    SettingsService.subtitleOutlineColorDefault,
  );

  set subtitleOutlineColor(String value) {
    if (!_isHexColor(value)) return;
    _commitDeferred(
      _kSubtitleOutlineColor,
      subtitleOutlineColor,
      value.toUpperCase(),
    );
  }
}

bool _isHexColor(String value) =>
    RegExp(r'^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$').hasMatch(value.trim());

String _safeColorPreference(String? value, String fallback) {
  if (value == null || !_isHexColor(value)) return fallback;
  return value.toUpperCase();
}
