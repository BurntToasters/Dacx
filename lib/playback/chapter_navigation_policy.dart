/// Pure chapter-step rules extracted from [PlayerScreen._stepChapter].
abstract final class ChapterNavigationPolicy {
  static int stepIndex({
    required int currentIndex,
    required int delta,
    required int chapterCount,
  }) {
    if (chapterCount <= 0) return 0;
    return (currentIndex + delta).clamp(0, chapterCount - 1);
  }

  /// A forward step clamped onto the chapter already playing does nothing.
  static bool isBlockedStep({
    required int currentIndex,
    required int next,
    required int delta,
  }) {
    return delta > 0 && next == currentIndex;
  }
}
