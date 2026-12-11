import 'dart:io';

/// OS-enforced lease over the self-update cache directory.
///
/// The lock file name is stable and the file is never deleted: deleting it
/// would let a second process lock a different inode and bypass the lease.
/// Ownership is decided by the OS file lock (plus the in-process guard below),
/// never by a PID or timestamp stored in the file, so a crashed holder is
/// recovered as soon as the kernel closes its handle.
///
/// Acquisition is non-blocking. A second process fails immediately; a second
/// `SelfUpdateService` object in the same process is rejected by the static
/// in-process set (POSIX advisory locks are granted per process, so they alone
/// cannot distinguish two service objects in one isolate).
class WindowsUpdateLease {
  WindowsUpdateLease._(this.path, this._key, this._handle);

  /// Stable file name inside the update cache directory.
  static const String fileName = '.update.lock';

  /// Paths currently owned by this isolate, keyed by absolute lock path.
  static final Set<String> _inProcessHeld = <String>{};

  final String path;
  final String _key;
  final RandomAccessFile _handle;
  bool _released = false;

  /// Tries to acquire the lease without waiting.
  ///
  /// Returns null when the update directory is already leased by another
  /// process or by another service object in this process. File-system errors
  /// also fail closed: no cleanup or download may proceed without ownership.
  static Future<WindowsUpdateLease?> tryAcquire({
    required Directory directory,
  }) async {
    final path = _lockPath(directory);
    final key = _keyFor(path);
    if (!_inProcessHeld.add(key)) return null;

    RandomAccessFile? handle;
    try {
      await directory.create(recursive: true);
      handle = await File(path).open(mode: FileMode.append);
      await handle.lock(FileLock.exclusive);
      return WindowsUpdateLease._(path, key, handle);
    } catch (_) {
      if (handle != null) {
        try {
          await handle.close();
        } catch (_) {
          // The lock was never acquired; nothing else to release.
        }
      }
      _inProcessHeld.remove(key);
      return null;
    }
  }

  bool get isReleased => _released;

  /// Releases the OS lock but keeps the lock file in place.
  Future<void> release() async {
    if (_released) return;
    _released = true;
    try {
      await _handle.unlock();
    } catch (_) {
      // Closing the handle below also drops the OS lock.
    } finally {
      try {
        await _handle.close();
      } catch (_) {
        // Best effort; process teardown still releases the OS lock.
      }
      _inProcessHeld.remove(_key);
    }
  }

  static String _keyFor(String path) {
    // Default macOS volumes are case-insensitive. Treat case variants as the
    // same directory so a second object cannot slip past the in-process guard
    // on a volume where POSIX record locks are granted per process anyway.
    return (Platform.isWindows || Platform.isMacOS) ? path.toLowerCase() : path;
  }

  static String _lockPath(Directory directory) {
    final base = directory.absolute.path;
    final separator = Platform.pathSeparator;
    if (base.endsWith(separator) || base.endsWith('/')) {
      return '$base$fileName';
    }
    return '$base$separator$fileName';
  }
}
