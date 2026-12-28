import 'dart:convert';

import '../services/path_probe.dart';

/// Playlist shape detected from a file's first bytes.
enum PlaylistKind { none, plain, hls }

/// Classifies a local file as a playlist by content, not by extension alone.
abstract final class PlaylistSniff {
  /// Only the head matters: playlist headers and HLS tags sit at the top.
  static const headBytes = 4 * 1024;

  static PlaylistKind kindOf(List<int> head) {
    final text = textOf(
      head.length > headBytes ? head.sublist(0, headBytes) : head,
    );
    final hasHeader =
        text.startsWith('#extm3u') || text.startsWith('[playlist]');
    if (!hasHeader) return PlaylistKind.none;
    return text.contains('#ext-x-') ? PlaylistKind.hls : PlaylistKind.plain;
  }

  /// The head as lowercase text, without a byte order mark or leading space.
  static String textOf(List<int> head) =>
      _decode(head).trimLeft().toLowerCase();

  static Future<PlaylistKind> probeFile(String path) async {
    final head = await PathProbe.readHead(path, headBytes);
    return head == null ? PlaylistKind.none : kindOf(head);
  }

  /// Skips a UTF-8 or UTF-16 BOM; malformed UTF-8 still keeps its ASCII head.
  static String _decode(List<int> head) {
    if (head.length >= 2) {
      final littleEndian = head[0] == 0xFF && head[1] == 0xFE;
      final bigEndian = head[0] == 0xFE && head[1] == 0xFF;
      if (littleEndian || bigEndian) {
        final units = <int>[];
        for (var i = 2; i + 1 < head.length; i += 2) {
          units.add(
            littleEndian
                ? head[i] | (head[i + 1] << 8)
                : (head[i] << 8) | head[i + 1],
          );
        }
        return String.fromCharCodes(units);
      }
    }
    var start = 0;
    if (head.length >= 3 &&
        head[0] == 0xEF &&
        head[1] == 0xBB &&
        head[2] == 0xBF) {
      start = 3;
    }
    return utf8.decode(head.sublist(start), allowMalformed: true);
  }
}
