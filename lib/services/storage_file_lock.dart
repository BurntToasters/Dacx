import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Cross-process advisory lock plus atomic JSON replacement helpers.
///
/// The lock is a persistent sidecar file next to the target (or in an explicit
/// test/sandbox directory). It is deliberately separate from the target so an
/// atomic rename or a delete of the target does not change which inode is
/// locked, and lock files are never deleted while another process might still
/// open them.
abstract final class StorageFileLock {
  static const _lockTimeout = Duration(seconds: 30);
  static const _retryDelay = Duration(milliseconds: 10);

  /// Completed tails per queue identity (case-folded sidecar path on macOS
  /// and Windows). POSIX advisory locks belong to the process, so two callers
  /// in one process must queue here before touching the OS lock. Entries are
  /// kept for the life of the process: removing a tail early could let a later
  /// caller overtake a waiter and share the process-wide POSIX lock.
  static final Map<String, Future<void>> _tails = <String, Future<void>>{};

  static String lockFilePath(String targetPath, {String? lockDirectory}) {
    final absolute = p.normalize(File(targetPath).absolute.path);
    if (lockDirectory == null) {
      // Keep the sidecar beside the data file so it shares the target's
      // permissions and filesystem. Resolve the existing parent through
      // symlinks to collapse directory aliases, but never resolve the target
      // itself: the lock must not follow the target inode across a rename.
      final parent = File(absolute).parent;
      var parentPath = parent.path;
      try {
        parentPath = parent.resolveSymbolicLinksSync();
      } catch (_) {
        // The parent may not exist yet; the write path will create it.
      }
      return p.join(parentPath, '${p.basename(absolute)}.lock');
    }
    // Explicit test/sandbox directory: use a path hash to keep unrelated
    // targets apart inside the scratch directory.
    // Windows and default macOS filesystems are case-insensitive. Lowercasing
    // on macOS can only over-serialize a case-sensitive volume, never weaken
    // exclusion for two spellings of the same file.
    final key = Platform.isWindows || Platform.isMacOS
        ? absolute.toLowerCase()
        : absolute;
    return p.join(lockDirectory, '${_pathHash(key)}.lock');
  }

  static String _pathHash(String value) {
    // FNV-1a. A collision only means two unrelated paths share one lock and
    // serialize unnecessarily; it cannot weaken exclusion for either path.
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(value)) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// Process-queue identity for a sidecar path. macOS and Windows can address
  /// one lock inode through case variants, but POSIX locks are per process, so
  /// the queue must fold case even on a case-sensitive macOS volume. The actual
  /// path used for IO is unchanged.
  static String queueKeyForPath(String lockPath) {
    return Platform.isWindows || Platform.isMacOS
        ? lockPath.toLowerCase()
        : lockPath;
  }

  static Future<T> withLock<T>(
    String targetPath,
    Future<T> Function() body, {
    String? lockDirectory,
  }) async {
    final lockPath = lockFilePath(targetPath, lockDirectory: lockDirectory);
    final queueKey = queueKeyForPath(lockPath);
    final previous = _tails[queueKey] ?? Future<void>.value();
    final tail = Completer<void>();
    _tails[queueKey] = tail.future;
    try {
      await previous;
    } catch (_) {
      tail.complete();
      rethrow;
    }

    RandomAccessFile? handle;
    var locked = false;
    try {
      final lockFile = File(lockPath);
      lockFile.parent.createSync(recursive: true);
      handle = await lockFile.open(mode: FileMode.append);
      await _acquire(handle);
      locked = true;
      return await body();
    } finally {
      if (handle != null) {
        if (locked) {
          try {
            await handle.unlock();
          } catch (_) {
            // The OS releases the lock when the descriptor closes.
          }
        }
        try {
          await handle.close();
        } catch (_) {
          // Best effort; the caller still receives the action result.
        }
      }
      tail.complete();
    }
  }

  static Future<void> _acquire(RandomAccessFile handle) async {
    final deadline = DateTime.now().add(_lockTimeout);
    while (true) {
      try {
        await handle.lock(FileLock.exclusive);
        return;
      } on FileSystemException {
        if (DateTime.now().isAfter(deadline)) rethrow;
        await Future<void>.delayed(_retryDelay);
      }
    }
  }
}

/// A JSON object file written through a temporary file and rename.
///
/// This is the read-modify-rename core used by the preferences store and is
/// exercised directly by the separate-process storage E2E worker.
class AtomicJsonFile {
  AtomicJsonFile(this.file, {this.lockDirectory});

  final File file;
  final String? lockDirectory;

  static const _renameRetries = 5;

  static Map<String, Object> decode(File file) {
    if (!file.existsSync()) return <String, Object>{};
    final text = file.readAsStringSync();
    if (text.isEmpty) return <String, Object>{};
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('Preferences file is not a JSON object.');
    }
    final map = <String, Object>{};
    decoded.forEach((key, value) {
      if (key is String && value != null) map[key] = value as Object;
    });
    return map;
  }

  static void writeAtomically(File target, Map<String, Object> map) {
    target.parent.createSync(recursive: true);
    final temp = File(
      '${target.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      temp.writeAsStringSync(jsonEncode(map), flush: true);
      // Windows can refuse a rename while another process reads the target.
      for (var attempt = 0; ; attempt++) {
        try {
          temp.renameSync(target.path);
          break;
        } on FileSystemException {
          if (attempt >= _renameRetries) rethrow;
          sleep(const Duration(milliseconds: 20));
        }
      }
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }

  Future<T> withLock<T>(Future<T> Function() body) {
    return StorageFileLock.withLock(
      file.path,
      body,
      lockDirectory: lockDirectory,
    );
  }

  /// Reads the current file, applies [change], and atomically replaces it
  /// while holding the cross-process sidecar lock. A corrupt file falls back
  /// to [fallback], matching the preferences store's last-good recovery.
  Future<Map<String, Object>> mutate(
    void Function(Map<String, Object> map) change, {
    Map<String, Object>? fallback,
  }) {
    return withLock(() async {
      Map<String, Object> map;
      try {
        map = decode(file);
      } on FormatException {
        map = Map<String, Object>.of(fallback ?? const <String, Object>{});
      }
      change(map);
      writeAtomically(file, map);
      return map;
    });
  }
}
