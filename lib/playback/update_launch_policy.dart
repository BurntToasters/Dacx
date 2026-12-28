/// Result of evaluating a post-update launch marker.
enum UpdateLaunchNoticeKind { none, success, failed }

class UpdateLaunchNoticeDecision {
  const UpdateLaunchNoticeDecision._(this.kind, this.targetVersion);

  const UpdateLaunchNoticeDecision.none()
    : this._(UpdateLaunchNoticeKind.none, null);

  const UpdateLaunchNoticeDecision.success(String version)
    : this._(UpdateLaunchNoticeKind.success, version);

  const UpdateLaunchNoticeDecision.failed(String version)
    : this._(UpdateLaunchNoticeKind.failed, version);

  final UpdateLaunchNoticeKind kind;
  final String? targetVersion;

  bool get shouldShow => kind != UpdateLaunchNoticeKind.none;
}

/// Pure logic for the post-update snackbar shown on next launch.
abstract final class UpdateLaunchPolicy {
  static const Duration _maxAge = Duration(days: 7);

  static UpdateLaunchNoticeDecision decide({
    required Map<String, Object?>? marker,
    required int nowEpochMs,
    required String actualVersion,
  }) {
    if (marker == null) return const UpdateLaunchNoticeDecision.none();
    final targetRaw = marker['target_version'];
    if (targetRaw is! String) return const UpdateLaunchNoticeDecision.none();
    final targetVersion = targetRaw;

    final startedRaw = marker['started_at_ms'];
    final startedAt = startedRaw is int
        ? startedRaw
        : startedRaw is num
        ? startedRaw.toInt()
        : null;
    if (startedAt != null) {
      final ageMs = nowEpochMs - startedAt;
      if (ageMs > _maxAge.inMilliseconds) {
        return const UpdateLaunchNoticeDecision.none();
      }
    }

    if (actualVersion == targetVersion) {
      return UpdateLaunchNoticeDecision.success(targetVersion);
    }
    return UpdateLaunchNoticeDecision.failed(targetVersion);
  }
}
