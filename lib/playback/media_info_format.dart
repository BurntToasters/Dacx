/// Formats raw mpv property strings for the media info dialog.
///
/// Each method returns null when the raw value is missing or not usable, so
/// the caller can show Unknown.
abstract final class MediaInfoFormat {
  /// `44100` becomes `44.1 kHz`, `48000` becomes `48 kHz`.
  static String? sampleRate(String? raw) {
    final hz = _positive(raw);
    if (hz == null) return null;
    return '${_trimmed(hz / 1000, 1)} kHz';
  }

  /// `320000` becomes `320 kbps`.
  static String? bitrate(String? raw) {
    final bps = _positive(raw);
    if (bps == null) return null;
    return '${(bps / 1000).round()} kbps';
  }

  /// Bytes in binary units: `5242880` becomes `5.0 MB`, smaller files use KB.
  static String? fileSize(String? raw) {
    final bytes = _positive(raw);
    if (bytes == null) return null;
    const kib = 1024.0;
    const mib = kib * 1024;
    if (bytes >= mib) return '${(bytes / mib).toStringAsFixed(1)} MB';
    return '${(bytes / kib).toStringAsFixed(1)} KB';
  }

  /// Up to three decimals with trailing zeros removed: `23.976`, `30`.
  static String? frameRate(String? raw) {
    final fps = _positive(raw);
    if (fps == null) return null;
    return _trimmed(fps, 3);
  }

  static double? _positive(String? raw) {
    final value = double.tryParse(raw?.trim() ?? '');
    if (value == null || !value.isFinite || value <= 0) return null;
    return value;
  }

  static String _trimmed(double value, int digits) {
    final text = value.toStringAsFixed(digits);
    if (!text.contains('.')) return text;
    return text.replaceFirst(RegExp(r'\.?0+$'), '');
  }
}
