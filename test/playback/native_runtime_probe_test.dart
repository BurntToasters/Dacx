import 'package:dacx/playback/native_runtime_probe.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NativeRuntimeProbe.resolveLibmpvPath', () {
    test('Linux succeeds when a default SONAME opens', () {
      expect(
        NativeRuntimeProbe.resolveLibmpvPath(
          isLinux: true,
          envLibraryPath: '',
          tryOpen: (name) => name == 'libmpv.so.2',
        ),
        'libmpv.so.2',
      );
    });

    test('Linux succeeds when LIBMPV_LIBRARY_PATH opens', () {
      expect(
        NativeRuntimeProbe.resolveLibmpvPath(
          isLinux: true,
          envLibraryPath: '/opt/lib/libmpv.so',
          tryOpen: (name) => name == '/opt/lib/libmpv.so',
        ),
        '/opt/lib/libmpv.so',
      );
    });

    test(
      'Linux falls through when env path fails then a default name works',
      () {
        expect(
          NativeRuntimeProbe.resolveLibmpvPath(
            isLinux: true,
            envLibraryPath: '/missing/libmpv.so',
            tryOpen: (name) => name == 'libmpv.so.1',
          ),
          'libmpv.so.1',
        );
      },
    );

    test('Linux is missing when nothing opens', () {
      expect(
        NativeRuntimeProbe.resolveLibmpvPath(
          isLinux: true,
          envLibraryPath: '/missing/libmpv.so',
          tryOpen: (_) => false,
        ),
        isNull,
      );
    });
  });
}
