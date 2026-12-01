/// Rules for treating a libmpv error as a failed load.
abstract final class EngineFailurePolicy {
  /// Lets libmpv settle before `idle-active` is read after an error.
  static const Duration settleDelay = Duration(milliseconds: 300);

  /// An error this close to a known end is treated as the normal end.
  static const Duration nearEndWindow = Duration(milliseconds: 1500);

  /// False when [duration] is unknown, so live streams keep the failure path.
  static bool isNearEnd(Duration position, Duration duration) =>
      duration > Duration.zero && duration - position <= nearEndWindow;

  /// Fatal only when libmpv is idle for the current, unstopped load that
  /// neither completed nor erred at its end.
  static bool isFatal({
    required String? idleActive,
    required bool hasSource,
    required bool stopInProgress,
    required bool generationCurrent,
    required bool completedThisLoad,
    required bool nearEnd,
  }) =>
      idleActive?.trim() == 'yes' &&
      hasSource &&
      !stopInProgress &&
      generationCurrent &&
      !completedThisLoad &&
      !nearEnd;

  /// True once every queue item has failed in a row (one full lap).
  static bool shouldStopAfterFailure({
    required int consecutiveFailures,
    required int queueLength,
  }) => consecutiveFailures >= queueLength;
}
