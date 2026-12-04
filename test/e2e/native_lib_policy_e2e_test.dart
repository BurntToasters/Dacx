import 'package:flutter_test/flutter_test.dart';
import 'package:dacx/playback/native_lib_policy.dart';

void main() {
  group('pinned native playback policy', () {
    test('accepts the pinned builder probe strings on all three platforms', () {
      for (final os in ['windows', 'macos', 'linux']) {
        expect(
          NativeLibPolicy.acceptsRuntime(
            ffmpegVersion: 'n9.0.2',
            mpvVersion: 'mpv v0.42.0',
            os: os,
          ),
          isTrue,
          reason: os,
        );
        expect(
          NativeLibPolicy.acceptsRuntime(
            ffmpegVersion: 'n6.0',
            mpvVersion: 'mpv v0.42.0',
            os: os,
          ),
          isFalse,
          reason: os,
        );
        expect(
          NativeLibPolicy.acceptsRuntime(
            ffmpegVersion: 'n9.0.2',
            mpvVersion: 'mpv v0.39.0',
            os: os,
          ),
          isFalse,
          reason: os,
        );
      }
    });

    test('allows only the macOS provider dirty suffix', () {
      expect(
        NativeLibPolicy.acceptsRuntime(
          ffmpegVersion: 'n9.0.2-dirty',
          mpvVersion: 'mpv v0.42.0-dirty',
          os: 'macos',
        ),
        isTrue,
      );
      for (final os in ['windows', 'linux']) {
        expect(
          NativeLibPolicy.acceptsRuntime(
            ffmpegVersion: 'n9.0.2-dirty',
            mpvVersion: 'mpv v0.42.0-dirty',
            os: os,
          ),
          isFalse,
          reason: os,
        );
      }
    });

    test('rejects legacy, malformed, and missing runtime versions', () {
      for (final ffmpeg in [null, '', ' ', '9.0.2-build', 'N-117622-gabcdef']) {
        expect(
          NativeLibPolicy.acceptsRuntime(
            ffmpegVersion: ffmpeg,
            mpvVersion: 'mpv 0.42.0',
            os: 'macos',
          ),
          isFalse,
          reason: '$ffmpeg',
        );
      }
      expect(
        NativeLibPolicy.acceptsRuntime(
          ffmpegVersion: 'n9.0.2',
          mpvVersion: 'mpv v0.42.0-rc1',
          os: 'windows',
        ),
        isFalse,
      );
      for (final os in ['windows', 'macos', 'linux']) {
        expect(
          NativeLibPolicy.acceptsRuntime(
            ffmpegVersion: 'n9.0.2',
            mpvVersion: 'mpv 0.42.0',
            os: os,
          ),
          isFalse,
          reason: 'the builder runtime string includes the literal v: $os',
        );
      }
    });
  });
}
