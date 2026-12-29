import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/playable_source.dart';
import '../services/path_probe.dart';
import 'player_path_utils.dart';
import 'playlist_sniff.dart';

/// Local playlist file helpers (`.m3u` / `.pls`, plus `.m3u8` whose content is
/// a plain playlist). HLS `.m3u8` stays a media source for mpv; not expanded.
abstract final class M3uPlaylist {
  static const extensions = {'m3u', 'pls'};

  static bool isPlaylistPath(String path) {
    final ext = p.extension(path).toLowerCase().replaceFirst('.', '');
    return extensions.contains(ext);
  }

  /// True when [path] should be parsed as a queue: `.m3u`, `.pls`, or a
  /// `.m3u8` whose head is a plain playlist rather than HLS.
  static Future<bool> isImportablePlaylist(String path) async {
    if (isPlaylistPath(path)) return true;
    final ext = p.extension(path).toLowerCase().replaceFirst('.', '');
    if (ext != 'm3u8') return false;
    final head = await PathProbe.readHead(path, PlaylistSniff.headBytes);
    return head != null && PlaylistSniff.isPlainM3u8Head(head);
  }

  /// Parses playlist [content]. Relative file entries resolve against [baseDir]
  /// when provided. Unsafe / empty entries are skipped.
  static List<PlayableSource> parse(String content, {String? baseDir}) {
    const bom = '\uFEFF';
    final stripped = content.startsWith(bom) ? content.substring(1) : content;
    final trimmed = stripped.trimLeft();
    if (trimmed.toLowerCase().startsWith('[playlist]')) {
      return _parsePls(stripped, baseDir: baseDir);
    }
    return _parseM3u(stripped, baseDir: baseDir);
  }

  static const maxBytes = 8 * 1024 * 1024;

  static Future<List<PlayableSource>> parseFile(String playlistPath) async {
    final file = File(playlistPath);
    final length = await file.length();
    if (length > maxBytes) {
      throw const FileSystemException('Playlist file is too large');
    }
    final content = decodeBytes(await file.readAsBytes());
    return parse(content, baseDir: p.dirname(playlistPath));
  }

  /// UTF-16 when a UTF-16 BOM is present. Otherwise UTF-8 first (BOM
  /// stripped), falling back to Windows-1252 for the legacy
  /// single-byte `.m3u` files many Windows tools still write. Every byte
  /// maps, so decoding never throws.
  static String decodeBytes(List<int> bytes) {
    if (bytes.length >= 2) {
      final littleEndian = bytes[0] == 0xFF && bytes[1] == 0xFE;
      final bigEndian = bytes[0] == 0xFE && bytes[1] == 0xFF;
      if (littleEndian || bigEndian) {
        final units = <int>[];
        for (var i = 2; i + 1 < bytes.length; i += 2) {
          units.add(
            littleEndian
                ? bytes[i] | (bytes[i + 1] << 8)
                : (bytes[i] << 8) | bytes[i + 1],
          );
        }
        return String.fromCharCodes(units);
      }
    }
    var start = 0;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      start = 3;
    }
    final body = start == 0 ? bytes : bytes.sublist(start);
    try {
      return utf8.decode(body);
    } on FormatException {
      return _decodeWindows1252(body);
    }
  }

  /// Windows-1252 for 0x80-0x9F; the five undefined bytes keep Latin-1.
  static String _decodeWindows1252(List<int> bytes) {
    const mapped = <int, int>{
      0x80: 0x20AC,
      0x82: 0x201A,
      0x83: 0x0192,
      0x84: 0x201E,
      0x85: 0x2026,
      0x86: 0x2020,
      0x87: 0x2021,
      0x88: 0x02C6,
      0x89: 0x2030,
      0x8A: 0x0160,
      0x8B: 0x2039,
      0x8C: 0x0152,
      0x8E: 0x017D,
      0x91: 0x2018,
      0x92: 0x2019,
      0x93: 0x201C,
      0x94: 0x201D,
      0x95: 0x2022,
      0x96: 0x2013,
      0x97: 0x2014,
      0x98: 0x02DC,
      0x99: 0x2122,
      0x9A: 0x0161,
      0x9B: 0x203A,
      0x9C: 0x0153,
      0x9E: 0x017E,
      0x9F: 0x0178,
    };
    return String.fromCharCodes([
      for (final byte in bytes) mapped[byte & 0xFF] ?? (byte & 0xFF),
    ]);
  }

  /// Serializes [sources] as an `#EXTM3U` playlist (absolute paths / URLs).
  static String encode(List<PlayableSource> sources) {
    final buf = StringBuffer('\uFEFF#EXTM3U\n');
    for (final source in sources) {
      if (!_encodable(source)) continue;
      final value = source.value.trim();
      final title = source.title;
      if (title != null) buf.writeln('#EXTINF:-1,$title');
      buf.writeln(value);
    }
    return buf.toString();
  }

  /// Items [encode] leaves out: empty, unsupported URLs and unsafe file paths.
  static int omittedCount(Iterable<PlayableSource> sources) =>
      sources.where((source) => !_encodable(source)).length;

  static bool _encodable(PlayableSource source) {
    final value = source.value.trim();
    if (value.isEmpty) return false;
    if (source.isUrl && !PlayableSource.isSupportedUrl(value)) return false;
    if (source.isFile && PlayerPathUtils.isUnsafeOpenPath(value)) return false;
    return true;
  }

  static final _extInfRe = RegExp(r'^#EXTINF:', caseSensitive: false);

  static List<PlayableSource> _parseM3u(String content, {String? baseDir}) {
    final out = <PlayableSource>[];
    String? pendingTitle;
    for (final rawLine in const LineSplitter().convert(content)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#')) {
        if (_extInfRe.hasMatch(line)) pendingTitle = _extInfTitle(line);
        continue;
      }
      final source = _entryToSource(
        line,
        baseDir: baseDir,
        title: pendingTitle,
      );
      pendingTitle = null;
      if (source != null) out.add(source);
    }
    return out;
  }

  static String? _extInfTitle(String line) {
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        inQuotes = !inQuotes;
      } else if (ch == ',' && !inQuotes) {
        return line.substring(i + 1);
      }
    }
    return null;
  }

  static List<PlayableSource> _parsePls(String content, {String? baseDir}) {
    final out = <PlayableSource>[];
    final fileRe = RegExp(r'^File(\d+)=(.+)$', caseSensitive: false);
    final titleRe = RegExp(r'^Title(\d+)=(.*)$', caseSensitive: false);
    final byIndex = <int, String>{};
    final titleByIndex = <int, String>{};
    for (final rawLine in const LineSplitter().convert(content)) {
      final line = rawLine.trim();
      final match = fileRe.firstMatch(line);
      if (match != null) {
        final index = int.tryParse(match.group(1)!);
        final value = match.group(2)?.trim();
        if (index == null || value == null || value.isEmpty) continue;
        byIndex[index] = value;
        continue;
      }
      final titleMatch = titleRe.firstMatch(line);
      if (titleMatch == null) continue;
      final index = int.tryParse(titleMatch.group(1)!);
      final value = titleMatch.group(2)?.trim();
      if (index == null || value == null || value.isEmpty) continue;
      titleByIndex[index] = value;
    }
    final keys = byIndex.keys.toList()..sort();
    for (final key in keys) {
      final source = _entryToSource(
        byIndex[key]!,
        baseDir: baseDir,
        title: titleByIndex[key],
      );
      if (source != null) out.add(source);
    }
    return out;
  }

  static PlayableSource? _entryToSource(
    String entry, {
    String? baseDir,
    String? title,
  }) {
    final trimmed = entry.trim();
    if (trimmed.isEmpty) return null;
    // Protocol URIs are checked before joining: a relative `lavfi://` entry
    // would otherwise become a local path and slip past the unsafe-path check.
    if (trimmed.contains('://') && PlayerPathUtils.isUnsafeOpenPath(trimmed)) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      if (!PlayableSource.isSupportedUrl(trimmed)) {
        return null;
      }
      return PlayableSource.url(trimmed, title: title);
    }
    var path = trimmed;
    // file:/// URIs → local path
    if (uri != null && uri.scheme == 'file') {
      try {
        path = uri.toFilePath();
      } catch (_) {
        return null;
      }
    } else if (!p.isAbsolute(path) &&
        !PlayerPathUtils.isUncPath(path) &&
        baseDir != null &&
        baseDir.isNotEmpty) {
      path = p.normalize(p.join(baseDir, path));
    }
    if (PlayerPathUtils.isUnsafeOpenPath(path)) return null;
    return PlayableSource.file(path, title: title);
  }
}
