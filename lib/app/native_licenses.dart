import 'package:flutter/foundation.dart';

bool _registered = false;

/// Adds the native libraries to the licences page. Flutter lists only Dart
/// packages by itself. See docs/NATIVE_DEPENDENCIES.md.
void registerNativeLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(
    () => Stream.fromIterable(const [
      LicenseEntryWithLineBreaks(['mpv'], _mpv),
      LicenseEntryWithLineBreaks(['FFmpeg'], _ffmpeg),
    ]),
  );
}

const _mpv = '''
Copyright (C) the mpv, MPlayer and mplayer2 projects

Dacx plays media with libmpv, built without its GPL-only parts. It is licensed under the GNU Lesser General Public License, version 2.1 or later.

https://mpv.io

$_shipped''';

const _ffmpeg = '''
Copyright (C) the FFmpeg developers

libmpv in Dacx uses libraries from the FFmpeg project. They are licensed under the GNU Lesser General Public License, version 2.1 or later.

This software is based in part on the work of the Independent JPEG Group.

https://ffmpeg.org

$_shipped''';

const _shipped =
    'The full licence text and the notices of all libraries built into libmpv '
    'are in the files COPYING.LGPLv2.1 and THIRD-PARTY-NOTICES, which are '
    'installed with Dacx. Source code and build scripts: '
    'https://github.com/BurntToasters/ffmpeg_osx-builder';
