import '../models/playable_source.dart';
import 'player_path_utils.dart';

enum RecentEntryKind { audio, video, url }

class RecentEntryPresentation {
  RecentEntryPresentation._({
    required this.stored,
    required this.title,
    required this.kind,
  });

  factory RecentEntryPresentation.fromStored(String stored) {
    final source =
        PlayableSource.fromStored(stored) ?? PlayableSource.file(stored);
    final name = source.displayName;
    return RecentEntryPresentation._(
      stored: stored,
      title: name.isEmpty ? stored : name,
      kind: _kindOf(source),
    );
  }

  /// The original string, passed back on open and shown as the tooltip.
  final String stored;
  final String title;
  final RecentEntryKind kind;

  static RecentEntryKind _kindOf(PlayableSource source) {
    if (source.isUrl) return RecentEntryKind.url;
    return PlayerPathUtils.isVideoExtension(source.extension ?? '')
        ? RecentEntryKind.video
        : RecentEntryKind.audio;
  }
}
