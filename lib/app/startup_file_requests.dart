import '../playback/cli_args_policy.dart';

/// CLI/Open With sources handed to the app shell during startup.
///
/// Creation is pure: it applies [CliArgsPolicy.sanitize] and never checks the
/// filesystem. Missing or stale-mount paths therefore cannot block the first
/// frame; the existing asynchronous source-load flow validates them later.
class StartupFileRequests {
  const StartupFileRequests({
    required this.initialFile,
    required this.queueFiles,
  });

  factory StartupFileRequests.fromArgs(
    List<String> args, {
    required bool isWindows,
    required String newInstanceFlag,
    int? maxItems,
  }) {
    final sources = CliArgsPolicy.sanitize(
      args,
      isWindows: isWindows,
      newInstanceFlag: newInstanceFlag,
      maxItems: maxItems,
    );
    return StartupFileRequests(
      initialFile: sources.isEmpty ? null : sources.first,
      queueFiles: sources.skip(1).toList(growable: false),
    );
  }

  final String? initialFile;
  final List<String> queueFiles;

  bool get isEmpty => initialFile == null && queueFiles.isEmpty;
}
