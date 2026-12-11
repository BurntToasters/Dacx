// Standalone two-process lease holder for the beta.2 update-concurrency E2E.
//
// This file deliberately imports only dart:io plus the dependency-free lease
// library, so it can be run with a plain `dart` executable (no Flutter
// packages, no network, no installer).
//
// Usage:
//   dart beta2_update_lock_worker.dart <lockDir> <readyFile> <releaseFile>

// Protocol:
//   - tries to acquire the update-directory lease
//   - writes "ready <pid>" to <readyFile> when acquired, or "busy" and exits 17
//   - polls <releaseFile> for at most 30 seconds, then releases and exits 0
import 'dart:io';

// ignore: avoid_relative_lib_imports
import '../../lib/services/self_update/windows_update_lease.dart';

Future<void> main(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln(
      'usage: beta2_update_lock_worker.dart <lockDir> <readyFile> <releaseFile>',
    );
    exitCode = 64;
    return;
  }

  final directory = Directory(args[0]);
  final readyFile = File(args[1]);
  final releaseFile = File(args[2]);

  final lease = await WindowsUpdateLease.tryAcquire(directory: directory);
  if (lease == null) {
    _publishStatus(readyFile, 'busy');
    exitCode = 17;
    return;
  }

  try {
    _publishStatus(readyFile, 'ready $pid');

    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (!releaseFile.existsSync() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  } finally {
    await lease.release();
  }
}

// Publishes a status atomically: the consumer polls for the requested ready
// path, so that path must never exist with partial contents.
void _publishStatus(File readyFile, String status) {
  readyFile.parent.createSync(recursive: true);
  final temp = File(
    '${readyFile.path}.$pid.'
    '${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  temp.writeAsStringSync(status, flush: true);
  temp.renameSync(readyFile.path);
}
