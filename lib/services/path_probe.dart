import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// Filesystem existence checks that run off the UI isolate. A sync stat on a
/// stale network mount can block for seconds and freeze the app.
abstract final class PathProbe {
  /// Runs checks inline instead of in an isolate. Widget tests run in a
  /// fake-async zone where `Isolate.run` never completes.
  @visibleForTesting
  static bool runInline = false;

  /// Keeps existence checks from finishing until this completes, like a
  /// network share that does not answer.
  @visibleForTesting
  static Future<void>? holdForTesting;

  /// Returns the subset of [paths] that exist as files.
  static Future<Set<String>> existingFiles(List<String> paths) async =>
      (await _run(paths, directories: false)).toSet();

  /// Returns the subset of [paths] that exist as directories.
  static Future<Set<String>> existingDirectories(List<String> paths) async =>
      (await _run(paths, directories: true)).toSet();

  static Future<Uint8List?> readHead(String path, int bytes) async {
    final count = bytes < 0 ? 0 : bytes;
    return offUi(() => readFileHead(path, count));
  }

  /// Runs blocking file work away from the UI isolate.
  static Future<T> offUi<T>(T Function() work) async =>
      runInline ? work() : await Isolate.run(work);

  static Future<bool> fileExists(String path) async =>
      (await _run([path], directories: false)).isNotEmpty;

  static Future<bool> directoryExists(String path) async =>
      (await _run([path], directories: true)).isNotEmpty;

  static Future<bool> fileOrDirectoryExists(String path) async =>
      await fileExists(path) || await directoryExists(path);

  static Future<List<String>> _run(
    List<String> paths, {
    required bool directories,
  }) async {
    if (paths.isEmpty) return const [];
    if (holdForTesting case final hold?) await hold;
    final copy = List<String>.of(paths, growable: false);
    if (runInline) return _existing(copy, directories: directories);
    return Isolate.run(() => _existing(copy, directories: directories));
  }
}

List<String> _existing(List<String> paths, {required bool directories}) {
  final existing = <String>[];
  for (final path in paths) {
    try {
      final found = directories
          ? Directory(path).existsSync()
          : File(path).existsSync();
      if (found) existing.add(path);
    } catch (_) {
      // Treat inaccessible paths as missing.
    }
  }
  return existing;
}

/// Reads the first [bytes] bytes; null when [path] is not a readable file.
Uint8List? readFileHead(String path, int bytes) {
  RandomAccessFile? file;
  try {
    file = File(path).openSync();
    final length = file.lengthSync();
    return file.readSync(length < bytes ? length : bytes);
  } catch (_) {
    return null;
  } finally {
    try {
      file?.closeSync();
    } catch (_) {
      // A failed close must not mask the read result.
    }
  }
}
