import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Makes every read of [file] fail until the returned callback runs.
void Function() makeUnreadable(File file) {
  if (Platform.isWindows) {
    // Another program's lock makes reads fail with a sharing violation.
    final other = file.openSync(mode: FileMode.append)
      ..lockSync(FileLock.exclusive);
    return () {
      other.unlockSync();
      other.closeSync();
    };
  }
  void chmod(String mode) =>
      expect(Process.runSync('chmod', [mode, file.path]).exitCode, 0);
  chmod('000');
  return () => chmod('644');
}
