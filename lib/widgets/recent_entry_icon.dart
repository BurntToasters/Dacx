import 'package:flutter/material.dart';

import '../playback/recent_entry_presentation.dart';

IconData recentEntryIcon(RecentEntryKind kind) => switch (kind) {
  RecentEntryKind.audio => Icons.music_note,
  RecentEntryKind.video => Icons.movie,
  RecentEntryKind.url => Icons.link,
};
