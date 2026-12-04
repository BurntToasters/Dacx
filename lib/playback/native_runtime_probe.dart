import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

final class _DlInfo extends Struct {
  external Pointer<Char> fileName;
  external Pointer<Void> baseAddress;
  external Pointer<Char> symbolName;
  external Pointer<Void> symbolAddress;
}

typedef _MpvCreateNative = Pointer<Void> Function();
typedef _DladdrNative = Int32 Function(Pointer<Void>, Pointer<_DlInfo>);
typedef _DladdrDart = int Function(Pointer<Void>, Pointer<_DlInfo>);

/// Discovers libmpv the same way media_kit initializes it.
///
/// Portable package providers are selected by their absolute in-package path.
/// Linux keeps compatibility discovery only for older DEB/RPM installations
/// that predate the portable formats.
abstract final class NativeRuntimeProbe {
  /// Names media_kit tries on GNU/Linux. Keep in sync with native_library.dart.
  static const linuxLibmpvNames = ['libmpv.so', 'libmpv.so.2', 'libmpv.so.1'];

  /// Returns the file backing the loaded Linux libmpv mapping.
  ///
  /// media_kit stores the requested soname when it opens `libmpv.so.2`, which
  /// is not necessarily the resolved file path. `/proc/self/maps` records the
  /// actual mapped file and lets packaged release proof compare it with the
  /// library inside the candidate bundle.
  static String? loadedLinuxLibmpvPath({File? mapsFile}) {
    if (!Platform.isLinux) return null;
    try {
      final lines = (mapsFile ?? File('/proc/self/maps')).readAsLinesSync();
      for (final line in lines) {
        final match = RegExp(r'^\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+(.+)$')
            .firstMatch(line);
        final mappedPath = match?.group(1)?.trim();
        if (mappedPath == null || mappedPath.endsWith(' (deleted)')) {
          continue;
        }
        if (!linuxLibmpvNames.contains(p.basename(mappedPath))) continue;
        return p.normalize(p.absolute(mappedPath));
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }

  /// Resolves the on-disk image that contains media_kit's loaded mpv_create.
  ///
  /// On macOS media_kit keeps the path passed to dlopen, which can be a
  /// relative `Mpv.framework/Mpv` request. dladdr identifies the actual image
  /// mapped by dyld, including the framework's resolved Versions/A path.
  static String? loadedMacLibmpvPath({required String requestedLibraryPath}) {
    if (!Platform.isMacOS || requestedLibraryPath.trim().isEmpty) return null;
    try {
      final library = DynamicLibrary.open(requestedLibraryPath);
      final symbol = library.lookup<NativeFunction<_MpvCreateNative>>(
        'mpv_create',
      );
      final dladdr = DynamicLibrary.process()
          .lookupFunction<_DladdrNative, _DladdrDart>('dladdr');
      final info = calloc<_DlInfo>();
      try {
        if (dladdr(symbol.cast<Void>(), info) == 0) return null;
        final imagePath = info.ref.fileName.cast<Utf8>().toDartString();
        if (imagePath.isEmpty || !p.isAbsolute(imagePath)) return null;
        return p.normalize(File(imagePath).resolveSymbolicLinksSync());
      } finally {
        calloc.free(info);
      }
    } catch (_) {
      return null;
    }
  }

  /// Path the packaged app is required to load for its platform.
  ///
  /// Returns null on unsupported platforms. Linux returns the portable bundle
  /// path even when absent so release evidence can compare against the exact
  /// expected location.
  static String? expectedBundledLibmpvPath({
    String? operatingSystem,
    String? executablePath,
  }) {
    final os = operatingSystem ?? Platform.operatingSystem;
    final executable = p.absolute(
      executablePath ?? Platform.resolvedExecutable,
    );
    final executableDirectory = p.dirname(executable);
    if (os == 'windows') {
      return p.normalize(p.join(executableDirectory, 'libmpv-2.dll'));
    }
    if (os == 'macos') {
      return p.normalize(
        p.join(
          p.dirname(executableDirectory),
          'Frameworks',
          'Mpv.framework',
          'Mpv',
        ),
      );
    }
    if (os == 'linux') {
      return p.normalize(p.join(executableDirectory, 'lib', 'libmpv.so.2'));
    }
    return null;
  }

  /// Resolves the library Dacx should pass to MediaKit.ensureInitialized.
  ///
  /// Windows and macOS always select the app-local provider path. Missing or
  /// broken payloads then fail during initialization instead of silently
  /// falling back to a system copy. Linux opens its exact bundled copy when
  /// present, and retains environment/SONAME discovery for historical DEB/RPM
  /// installations.
  static String? resolvePackagedLibmpvPath({
    String? operatingSystem,
    String? executablePath,
    String? envLibraryPath,
    bool Function(String path)? fileExists,
    bool Function(String name)? tryOpen,
  }) {
    final os = operatingSystem ?? Platform.operatingSystem;
    if (os == 'linux') {
      return resolveLibmpvPath(
        isLinux: true,
        executablePath: executablePath,
        envLibraryPath: envLibraryPath,
        fileExists: fileExists,
        tryOpen: tryOpen,
      );
    }
    if (os == 'windows' || os == 'macos') {
      return expectedBundledLibmpvPath(
        operatingSystem: os,
        executablePath: executablePath,
      );
    }
    return null;
  }

  /// Resolves Linux libmpv the same way Dacx initializes media_kit.
  ///
  /// If the executable sits beside lib/libmpv.so.2, that exact file wins.
  /// A broken bundled library is reported as unavailable instead of silently
  /// falling back to a potentially different host decoder. Older distro
  /// installs without a bundled file retain environment and SONAME discovery.
  static String? resolveLibmpvPath({
    bool? isLinux,
    String? executablePath,
    String? envLibraryPath,
    bool Function(String path)? fileExists,
    bool Function(String name)? tryOpen,
  }) {
    final linux = isLinux ?? Platform.isLinux;
    if (!linux) return null;

    final open = tryOpen ?? _defaultTryOpen;
    final exists = fileExists ?? (path) => File(path).existsSync();
    final executable = p.absolute(
      executablePath ?? Platform.resolvedExecutable,
    );
    final bundled = expectedBundledLibmpvPath(
      operatingSystem: 'linux',
      executablePath: executable,
    )!;
    if (exists(bundled)) return open(bundled) ? bundled : null;

    final env = envLibraryPath ?? Platform.environment['LIBMPV_LIBRARY_PATH'];
    if (env != null && env.isNotEmpty && open(env)) return env;
    for (final name in linuxLibmpvNames) {
      if (open(name)) return name;
    }
    return null;
  }

  /// Whether libmpv can be opened. On portable Windows/macOS, initialization
  /// is attempted later against the absolute app-local provider path.
  static bool libmpvAvailable({
    bool? isLinux,
    String? executablePath,
    String? envLibraryPath,
    bool Function(String path)? fileExists,
    bool Function(String name)? tryOpen,
  }) {
    final linux = isLinux ?? Platform.isLinux;
    if (!linux) return true;
    return resolveLibmpvPath(
          isLinux: true,
          executablePath: executablePath,
          envLibraryPath: envLibraryPath,
          fileExists: fileExists,
          tryOpen: tryOpen,
        ) !=
        null;
  }

  static bool _defaultTryOpen(String name) {
    try {
      DynamicLibrary.open(name);
      return true;
    } catch (_) {
      return false;
    }
  }
}
