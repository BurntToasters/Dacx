abstract final class NativeLibPolicy {
  static const minimumFfmpegRelease = (7, 1);
  static const minimumFfmpegGitRevision = 117622;

  // Runtime compatibility only. The old macOS build must not earn release
  // proof; see docs/NATIVE_DEPENDENCIES.md for the required decoder refresh.
  static const macosMinimumFfmpegRelease = (6, 0);

  static bool acceptsFfmpeg(
    String? version, {
    required String os,
    bool forRelease = false,
  }) {
    final value = version?.trim() ?? '';
    if (os == 'linux') return !forRelease || value.isNotEmpty;
    final git = RegExp(r'^N-(\d+)-g[0-9a-f]+').firstMatch(value);
    if (git != null) {
      return int.parse(git.group(1)!) >= minimumFfmpegGitRevision;
    }
    final release = RegExp(r'^n?(\d+)\.(\d+)').firstMatch(value);
    if (release == null) return false;
    final major = int.parse(release.group(1)!);
    final minor = int.parse(release.group(2)!);
    final (minMajor, minMinor) = os == 'macos' && !forRelease
        ? macosMinimumFfmpegRelease
        : minimumFfmpegRelease;
    return major > minMajor || (major == minMajor && minor >= minMinor);
  }
}
