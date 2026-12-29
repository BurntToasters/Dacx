import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/playable_source.dart';
import '../services/path_probe.dart';
import 'player_path_utils.dart';
import 'playlist_sniff.dart';

/// What the engine may open besides the media it was given.
enum MediaReferences {
  /// Nothing else. The rule for most local files.
  none,

  /// Other local files: parts of a Matroska film, or of a checked playlist.
  local,

  /// Web addresses, but no files on this computer.
  web,

  /// The media names a network share or another unsafe place. Do not open it.
  unsafe,
}

/// Decides by content what a file may open. The engine follows addresses in
/// text files such as cue sheets, whatever the file is called, and on Windows
/// a network share among them makes the PC sign in to that server.
abstract final class MediaReferencePolicy {
  static const _matroskaMagic = [0x1A, 0x45, 0xDF, 0xA3];

  /// Starts of the text formats that name other files.
  static final _referenceText = RegExp(
    r'^(?:#?\s*mpv edl|#extm3u|ffconcat|\[(?:reference|internetshortcut|playlist)\]'
    r'|(?:rem|file|title|performer|songwriter|catalog|cdtextfile|track)\s)',
  );

  /// Cover art names that the engine looks for next to any file.
  static const _coverNames = {
    'albumart',
    'albumartsmall',
    'album',
    'cover',
    'front',
    'folder',
    '.folder',
    'thumb',
  };

  /// Playlists and plain text. The engine never adds these to other media.
  static const _neverAdded = {
    '.m3u',
    '.m3u8',
    '.pls',
    '.cue',
    '.url',
    '.txt',
    '.nfo',
  };

  static Future<MediaReferences> inspect(String uri) async {
    if (PlayableSource.isSupportedUrl(uri)) return MediaReferences.web;
    return PathProbe.offUi(() => _inspectFile(uri));
  }

  static MediaReferences _inspectFile(String uri) {
    final path = uri.toLowerCase().startsWith('file:')
        ? Uri.parse(uri).toFilePath()
        : uri;
    final head = readFileHead(path, PlaylistSniff.headBytes);
    if (head == null) return MediaReferences.none;
    final isMatroska =
        head.length >= _matroskaMagic.length &&
        Iterable<int>.generate(_matroskaMagic.length)
            .every((i) => head[i] == _matroskaMagic[i]);
    if (isMatroska) {
      // Ordered chapters are lost without this, and Matroska can only name
      // other Matroska files in its own folder.
      return _hasReferenceTextBeside(path)
          ? MediaReferences.none
          : MediaReferences.local;
    }
    if (PlaylistSniff.kindOf(head) != PlaylistKind.hls) {
      return MediaReferences.none;
    }
    if (_hasReferenceTextBeside(path)) return MediaReferences.unsafe;
    return _HlsCheck().run(path);
  }

  /// True when a file that the engine would load together with [path], such as
  /// a subtitle file of the same name, is text that names other files.
  static bool _hasReferenceTextBeside(String path) {
    final own = p.basename(path);
    final stem = p.basenameWithoutExtension(path).toLowerCase();
    try {
      for (final entry in File(path).parent.listSync().whereType<File>()) {
        final name = p.basename(entry.path);
        if (name == own) continue;
        final lower = name.toLowerCase();
        if (!lower.startsWith(stem) &&
            !_coverNames.contains(p.basenameWithoutExtension(lower))) {
          continue;
        }
        if (_neverAdded.contains(p.extension(lower))) continue;
        final head = readFileHead(entry.path, 256);
        if (head != null &&
            _referenceText.hasMatch(PlaylistSniff.textOf(head))) {
          return true;
        }
      }
    } on FileSystemException {
      // A folder that cannot be listed gives the engine nothing to load.
    }
    return false;
  }
}

/// Follows a local HLS playlist through every local file it names.
class _HlsCheck {
  static const _maxPlaylistBytes = 8 * 1024 * 1024;
  static const _maxPlaylists = 64;
  static const _maxEntries = 50000;

  static final _uriAttribute = RegExp(
    r'URI\s*=\s*(?:"([^"]*)"?|([^,\s]*))',
    caseSensitive: false,
  );

  /// Tags whose addresses the engine never opens. Any other tag counts, so
  /// that a newer engine cannot read one that was not checked.
  static final _unreadTag = RegExp(
    r'^#(?!EXT)|^#EXT-X-(?:DATERANGE|SESSION-DATA|CONTENT-STEERING):',
  );
  static final _scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]+:');
  static final _webScheme = RegExp(r'^https?:', caseSensitive: false);

  final _playlists = <String>{};
  final _entries = <String>{};
  bool _web = false;
  bool _local = false;

  MediaReferences run(String path) {
    // With both, a web playlist could name files on this computer.
    if (!_checkPlaylist(path) || (_web && _local)) {
      return MediaReferences.unsafe;
    }
    return _web ? MediaReferences.web : MediaReferences.local;
  }

  bool _checkPlaylist(String path) {
    if (!_playlists.add(p.normalize(path))) return true;
    if (_playlists.length > _maxPlaylists) return false;
    final String text;
    try {
      final file = File(path);
      if (!file.existsSync()) return true;
      if (file.lengthSync() > _maxPlaylistBytes) return false;
      text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    } on FileSystemException {
      return false;
    }
    var namesPlaylist = false;
    for (final line in text.split(RegExp(r'[\r\n]'))) {
      if (!line.startsWith('#')) {
        if (line.trim().isEmpty) continue;
        if (!_checkEntry(path, line, isPlaylist: namesPlaylist)) return false;
        namesPlaylist = false;
        continue;
      }
      final tag = line.toUpperCase();
      if (_unreadTag.hasMatch(tag)) continue;
      if (tag.startsWith('#EXT-X-STREAM-INF')) namesPlaylist = true;
      final isPlaylist =
          tag.startsWith('#EXT-X-MEDIA') ||
          tag.startsWith('#EXT-X-I-FRAME-STREAM-INF');
      for (final match in _uriAttribute.allMatches(line)) {
        final uri = match.group(1) ?? match.group(2) ?? '';
        if (uri.trim().isEmpty) continue;
        if (!_checkEntry(path, uri, isPlaylist: isPlaylist)) return false;
      }
    }
    return true;
  }

  bool _checkEntry(String playlist, String raw, {required bool isPlaylist}) {
    final trimmed = raw.trim();
    if (_webScheme.hasMatch(trimmed)) {
      _web = true;
      return true;
    }
    // Also refuses `file:` and `data:`, which can hide another playlist.
    if (_scheme.hasMatch(trimmed) ||
        PlayerPathUtils.isUnsafeOpenPath(trimmed)) {
      return false;
    }
    _local = true;
    final name = raw.trimRight();
    // The engine may cut a query or fragment off, so check both names.
    for (final candidate in {name, name.split(RegExp('[?#]')).first}) {
      if (candidate.isEmpty) continue;
      final path = p.join(p.dirname(playlist), candidate);
      if (!isPlaylist) {
        if (!_entries.add(path)) continue;
        if (_entries.length > _maxEntries) return false;
        final head = readFileHead(path, 64);
        if (head == null || PlaylistSniff.kindOf(head) == PlaylistKind.none) {
          continue;
        }
      }
      if (!_checkPlaylist(path)) return false;
    }
    return true;
  }
}
