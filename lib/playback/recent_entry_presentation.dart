import 'package:path/path.dart' as p;

import '../models/playable_source.dart';
import 'player_path_utils.dart';

enum RecentEntryKind { audio, video, url }

class RecentEntryPresentation {
  RecentEntryPresentation._({
    required this.stored,
    required this.title,
    required this.location,
    required this.kind,
  });

  factory RecentEntryPresentation.fromStored(String stored) {
    final source =
        PlayableSource.fromStored(stored) ?? PlayableSource.file(stored);
    final name = source.displayName;
    return RecentEntryPresentation._(
      stored: stored,
      title: name.isEmpty ? stored : name,
      location: source.isUrl
          ? Uri.tryParse(source.value)?.host ?? ''
          : _parentFolderName(source.value),
      kind: _kindOf(source),
    );
  }

  /// The original string, passed back on open and shown as the tooltip.
  final String stored;
  final String title;

  /// Parent folder name for a file, or host for a URL. Empty when there is none.
  final String location;
  final RecentEntryKind kind;

  static String _parentFolderName(String value) {
    final context = PlayerPathUtils.isUncPath(value) ? p.windows : p.context;
    final dir = context.dirname(value);
    // A root (or `.`) is its own dirname, so it has no folder name.
    if (dir == context.dirname(dir)) return '';
    return context.basename(dir).trim();
  }

  static RecentEntryKind _kindOf(PlayableSource source) {
    if (source.isUrl) return RecentEntryKind.url;
    return PlayerPathUtils.isVideoExtension(source.extension ?? '')
        ? RecentEntryKind.video
        : RecentEntryKind.audio;
  }
}
