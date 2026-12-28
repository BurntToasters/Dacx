import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit/src/player/native/core/native_library.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/audio_filter_chain.dart';
import 'package:dacx/playback/media_info_format.dart';
import 'package:dacx/playback/native_lib_policy.dart';
import 'package:dacx/playback/native_runtime_probe.dart';
import 'package:dacx/services/advanced_playback_controller.dart';
import 'package:dacx/services/equalizer_service.dart';
import 'package:dacx/services/player_service.dart';
import 'package:dacx/services/settings_service.dart';

import '../test/support/audit10_report.dart';
import '../test/support/audit13_report.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final report = Audit10Report(
    'engine-real',
    expectedIds: const ['M1.10', 'M16.5', 'M16.6'],
  );
  tearDownAll(report.write);

  late PlayerService service;
  late Directory dir;
  late String media;

  setUp(() async {
    final fixture = Platform.environment['DACX_E2E_FIXTURE'];
    if (fixture == null || fixture.trim().isEmpty) {
      fail('DACX_E2E_FIXTURE is required');
    }
    MediaKit.ensureInitialized(
      libmpv: NativeRuntimeProbe.resolvePackagedLibmpvPath(),
    );
    dir = Directory.systemTemp.createTempSync('dacx-libmpv-');
    media = p.join(dir.path, 'media.wav');
    File(fixture).copySync(media);
    service = PlayerService();
    // Runners without an audio device leave track-list empty on the default
    // output; DACX_E2E_AUDIO_OUTPUT=null forces the null output.
    final audioOutput = Platform.environment['DACX_E2E_AUDIO_OUTPUT']?.trim();
    if (audioOutput != null && audioOutput.isNotEmpty) {
      expect(
        await service.setProperty('ao', audioOutput),
        isTrue,
        reason: 'ao=$audioOutput was not applied',
      );
    }
  });

  tearDown(() async {
    await service.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<int> trackCount() async =>
      int.tryParse(await service.getProperty('track-list/count') ?? '') ?? -1;

  Future<void> openAndSettle(WidgetTester tester, String path) async {
    await tester.runAsync(() async {
      await service.open(path, play: false);
      for (var i = 0; i < 50 && await trackCount() < 1; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    });
  }

  testWidgets('bundled FFmpeg meets the refresh policy', (tester) async {
    await openAndSettle(tester, media);
    final ffmpeg = await tester.runAsync(
      () => service.getProperty('ffmpeg-version'),
    );
    final mpv = await tester.runAsync(() => service.getProperty('mpv-version'));
    debugPrint('libmpv contract: $mpv, FFmpeg $ffmpeg');
    expect(
      NativeLibPolicy.acceptsRuntime(
        ffmpegVersion: ffmpeg,
        mpvVersion: mpv,
        os: Platform.operatingSystem,
      ),
      isTrue,
      reason: 'Expected FFmpeg n9.0.2/mpv v0.42.0; received $ffmpeg/$mpv',
    );
  });

  testWidgets('loaded pinned library renders, seeks, and displays subtitles', (
    tester,
  ) async {
    final video = p.join(dir.path, 'release-smoke.avi');
    File(video).writeAsBytesSync(_rawAvi(width: 64, height: 48, frames: 250));
    final subtitle = File(p.join(dir.path, 'release-smoke.srt'))
      ..writeAsStringSync(
        '1\n00:00:00,000 --> 00:00:05,500\nDacx release smoke fixture\n',
      );
    final expectedLibrary = NativeRuntimeProbe.expectedBundledLibmpvPath();
    final loadedLibrary = NativeLibrary.path;
    expect(expectedLibrary, isNotNull);
    expect(
      p.normalize(loadedLibrary),
      p.normalize(expectedLibrary!),
      reason: 'media_kit must load the library beside this packaged executable',
    );
    expect(File(loadedLibrary).existsSync(), isTrue);
    final ffmpeg = await tester.runAsync(
      () => service.getProperty('ffmpeg-version'),
    );
    final mpv = await tester.runAsync(() => service.getProperty('mpv-version'));
    expect(
      NativeLibPolicy.acceptsRuntime(
        ffmpegVersion: ffmpeg,
        mpvVersion: mpv,
        os: Platform.operatingSystem,
      ),
      isTrue,
      reason: 'Pinned native versions required; received $ffmpeg/$mpv',
    );

    // Without a VideoController media_kit leaves vid=no, so nothing decodes.
    await tester.runAsync(() => service.setProperty('vid', 'auto'));
    await tester.runAsync(() => service.open(video, play: true));
    for (var i = 0; i < 50; i++) {
      final width = await tester.runAsync(
        () => service.getProperty('video-params/w'),
      );
      if ((int.tryParse(width ?? '') ?? 0) > 0) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    }
    expect(
      int.tryParse(
            await tester.runAsync(
                  () async =>
                      (await service.getProperty('video-params/w')) ?? '',
                ) ??
                '',
          ) ??
          0,
      greaterThan(0),
    );
    expect(
      await tester.runAsync(() => service.addExternalSubtitle(subtitle.path)),
      isTrue,
    );
    await tester.runAsync(() => service.seek(const Duration(seconds: 1)));
    String? subtitleText;
    double? position;
    for (var i = 0; i < 30; i++) {
      subtitleText = await tester.runAsync(
        () async => (await service.getProperty('sub-text')) ?? '',
      );
      position = double.tryParse(
        await tester.runAsync(
              () async => (await service.getProperty('time-pos')) ?? '',
            ) ??
            '',
      );
      if ((subtitleText ?? '').contains('Dacx release smoke fixture') &&
          (position ?? 0) >= 0.8) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    }
    expect(position, greaterThanOrEqualTo(0.8));
    expect(subtitleText, contains('Dacx release smoke fixture'));
    final png = await tester.runAsync(
      () => service.player.screenshot(
        format: 'image/png',
        includeLibassSubtitles: true,
      ),
    );
    expect(png, isNotNull);
    expect(png!.length, greaterThan(32));
    expect(png.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
    final image = ByteData.sublistView(png);
    expect(image.getUint32(16, Endian.big), greaterThan(0));
    expect(image.getUint32(20, Endian.big), greaterThan(0));

    if (Platform.isMacOS) {
      final lipo = Process.runSync('/usr/bin/lipo', ['-archs', loadedLibrary]);
      expect(
        lipo.exitCode,
        0,
        reason: 'lipo must inspect the universal framework',
      );
      final slices = (lipo.stdout as String).trim().split(RegExp(r'\s+'))
        ..sort();
      // Debug builds keep only the active architecture. The build phase
      // checks that Release builds stay universal.
      expect(slices, kDebugMode ? isNotEmpty : ['arm64', 'x86_64']);
    }
  });

  testWidgets('external subtitle and audio attach to the current file', (
    tester,
  ) async {
    await openAndSettle(tester, media);
    final srt = File(p.join(dir.path, 'extra.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:05,000\ncontract\n');
    final audio = p.join(dir.path, 'extra.wav');
    File(media).copySync(audio);
    final before = (await tester.runAsync(trackCount))!;
    expect(before, greaterThan(0));
    expect(
      await tester.runAsync(() => service.addExternalSubtitle(srt.path)),
      isTrue,
    );
    expect(await tester.runAsync(trackCount), before + 1);
    expect(
      await tester.runAsync(() => service.addExternalAudio(audio)),
      isTrue,
    );
    expect(await tester.runAsync(trackCount), before + 2);
    final missing = p.join(dir.path, 'missing.srt');
    expect(
      await tester.runAsync(() => service.addExternalSubtitle(missing)),
      isFalse,
    );
    expect(await tester.runAsync(trackCount), before + 2);
  });

  testWidgets('enabling then disabling the equalizer clears af', (
    tester,
  ) async {
    await openAndSettle(tester, media);
    final bands = kEqPresets.firstWhere((p) => p.id == 'bass_boost').gains;
    final enabled = (await tester.runAsync(
      () => AudioFilterChain.apply(
        lastAppliedChain: null,
        eqEnabled: true,
        eqBands: bands,
        setAudioFilter: service.setAudioFilter,
      ),
    ))!;
    expect(enabled.failed, isFalse);
    expect(await tester.runAsync(() => service.getProperty('af')), isNotEmpty);
    final disabled = (await tester.runAsync(
      () => AudioFilterChain.apply(
        lastAppliedChain: enabled.appliedChain,
        eqEnabled: false,
        eqBands: bands,
        setAudioFilter: service.setAudioFilter,
      ),
    ))!;
    expect(disabled.failed, isFalse);
    expect(await tester.runAsync(() => service.getProperty('af')), '');
  });

  testWidgets(
    'a text file named broken.mp3 raises an engine error and goes idle',
    (tester) async {
      final broken = p.join(dir.path, 'broken.mp3');
      File(broken).writeAsStringSync('this is plain text, not audio\n');
      final errors = <String>[];
      final sub = service.engineErrorStream.listen(errors.add);
      addTearDown(sub.cancel);
      await tester.runAsync(() async {
        await service.open(broken, play: true);
        for (
          var i = 0;
          i < 30 &&
              (errors.isEmpty ||
                  await service.getProperty('idle-active') != 'yes');
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      });
      expect(errors, isNotEmpty, reason: 'no engine error for a text file');
      expect(
        await tester.runAsync(() => service.getProperty('idle-active')),
        'yes',
      );
      report.pass('M1.10');
    },
  );

  /// Polls [names] until each is non-empty or about 5 s pass.
  Future<Map<String, String?>> readWhenReady(
    WidgetTester tester,
    List<String> names,
  ) async {
    final values = <String, String?>{};
    await tester.runAsync(() async {
      for (var i = 0; i < 50; i++) {
        for (final name in names) {
          values[name] = (await service.getProperty(name))?.trim();
        }
        if (values.values.every((v) => v != null && v.isNotEmpty)) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    });
    return values;
  }

  testWidgets('media info properties exist for the audio fixture', (
    tester,
  ) async {
    await tester.runAsync(() => service.open(media, play: true));
    final values = await readWhenReady(tester, const [
      'audio-codec-name',
      'audio-params/samplerate',
      'audio-params/channel-count',
      'file-size',
    ]);
    final bitrates = await readWhenReady(tester, const [
      'audio-bitrate',
      'video-bitrate',
    ]);
    debugPrint('libmpv media info (audio): $values $bitrates');
    for (final entry in values.entries) {
      expect(entry.value, isNotEmpty, reason: '${entry.key} is empty');
    }
    expect(
      MediaInfoFormat.sampleRate(values['audio-params/samplerate']),
      isNotNull,
    );
    expect(MediaInfoFormat.fileSize(values['file-size']), isNotNull);
    report.pass('M16.5');
  });

  testWidgets('media info properties exist for a generated video', (
    tester,
  ) async {
    // Uncompressed AVI (avi demuxer and rawvideo decoder are bundled on every
    // platform; Y4M is not), so no encoder is needed.
    final video = p.join(dir.path, 'video.avi');
    File(video).writeAsBytesSync(_rawAvi(width: 16, height: 16, frames: 250));

    // Without a VideoController media_kit leaves vid=no, so a video-only file
    // ends at once. The app attaches one; here video is enabled by hand.
    await tester.runAsync(() => service.setProperty('vid', 'auto'));
    await tester.runAsync(() => service.open(video, play: true));
    final values = await readWhenReady(tester, const [
      'video-format',
      'container-fps',
    ]);
    debugPrint('libmpv media info (video): $values');
    expect(values['video-format'], isNotEmpty);
    expect(MediaInfoFormat.frameRate(values['container-fps']), '25');
    report.pass('M16.6');
  });

  /// Waits until [ready], for at most 5 s. The caller checks the result.
  Future<void> until(Future<bool> Function() ready) async {
    for (var i = 0; i < 100 && !await ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  final trackReport = Audit13Report(
    'engine-tracks',
    expectedIds: const ['M2.1', 'M2.2', 'M2.3', 'M2.4', 'M2.5'],
  );
  tearDownAll(trackReport.write);

  testWidgets('track lists survive the end of a file and a replay', (
    tester,
  ) async {
    await tester.runAsync(() async {
      var tracks = const Tracks();
      var selected = const Track();
      var ends = 0;
      for (final sub in [
        service.tracksStream.listen((value) => tracks = value),
        service.trackStream.listen((value) => selected = value),
        service.completedStream.listen((done) => ends += done ? 1 : 0),
      ]) {
        addTearDown(sub.cancel);
      }
      bool listed() =>
          tracks.video.any((track) => track.id == '1') &&
          tracks.subtitle.any((track) => track.id == '1');

      final video = p.join(dir.path, 'short.avi');
      File(video).writeAsBytesSync(_rawAvi(width: 16, height: 16, frames: 12));
      final subtitle = p.join(dir.path, 'short.srt');
      File(subtitle)
          .writeAsStringSync('1\n00:00:00,000 --> 00:00:05,000\ntext\n');
      await service.setProperty('vid', 'auto');
      await service.open(video, play: false);
      await until(() async => tracks.video.any((track) => track.id == '1'));
      await service.addExternalSubtitle(subtitle);
      await until(() async => listed());
      expect(listed(), isTrue, reason: 'before the end: $tracks');
      await service.setSubtitleTrack(const SubtitleTrack('1', null, null));

      Future<void> playToEnd(int nth) async {
        await service.play();
        await until(() async => ends == nth);
        // The engine library empties its lists right after the end.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(ends, nth);
      }

      await playToEnd(1);
      expect(listed(), isTrue, reason: 'after the end: $tracks');
      trackReport.pass('M2.1');
      expect(selected.subtitle.id, '1');
      trackReport.pass('M2.3');
      await playToEnd(2);
      expect(listed(), isTrue, reason: 'after a replay: $tracks');
      trackReport.pass('M2.2');

      await service.open(media, play: false);
      await until(() async => tracks.audio.any((track) => track.id == '1'));
      expect(tracks.audio.map((track) => track.id), contains('1'));
      expect(listed(), isFalse, reason: 'after another file: $tracks');
      expect(tracks.video.map((track) => track.id), isNot(contains('1')));
      expect(tracks.subtitle.map((track) => track.id), isNot(contains('1')));
      trackReport.pass('M2.5');
      await service.stop();
      await until(() async => tracks == const Tracks());
      expect(tracks, const Tracks());
      trackReport.pass('M2.4');
    });
  });

  final subtitleReport = Audit13Report(
    'engine-subtitles',
    expectedIds: const [
      'M6.1',
      'M6.2',
      'M6.3',
      'M6.4',
      'M6.5',
      'M6.6',
      'M6.7',
      'M6.8',
    ],
  );
  tearDownAll(subtitleReport.write);

  testWidgets('subtitle settings and image subtitles are drawn', (
    tester,
  ) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({
        'settings_schema_version': SettingsService.currentSchemaVersion,
        'advanced_playback_tools_enabled': true,
      });
      final settings = SettingsService(await SharedPreferences.getInstance());
      addTearDown(settings.dispose);
      final tools = AdvancedPlaybackController(
        settings: settings,
        player: service,
      );
      addTearDown(tools.dispose);

      final video = p.join(dir.path, 'grey.avi');
      File(video).writeAsBytesSync(_rawAvi(width: 640, height: 360, frames: 8));
      final text = p.join(dir.path, 'text.srt');
      File(text)
          .writeAsStringSync('1\n00:00:00,000 --> 00:00:05,000\nMMMMMM\n');
      await service.setProperty('vid', 'auto');
      await service.open(video, play: false);
      await tools.setSource(PlayableSource.file(video));
      await until(
        () async => await service.getProperty('video-params/w') == '640',
      );
      await service.addExternalSubtitle(text);
      await until(
        () async => (await service.getProperty('sub-text')) == 'MMMMMM',
      );

      Future<_Drawn> drawn({bool subtitles = true}) async => _Drawn.of(
        (await service.player.screenshot(
          format: 'image/png',
          includeLibassSubtitles: subtitles,
        ))!,
      );
      Future<_Drawn> styled({
        int size = 60,
        int position = 100,
        double outline = 2,
      }) async {
        settings
          ..subtitleFontSize = size
          ..subtitlePosition = position
          ..subtitleOutlineSize = outline
          ..subtitleTextColor = '#FFFF00FF'
          ..subtitleOutlineColor = '#0000FFFF';
        await tools.applySubtitleAppearance();
        expect(tools.error, isNull);
        return drawn();
      }

      final plain = await drawn();
      expect(plain.count, greaterThan(200), reason: 'no subtitle text');
      subtitleReport.pass('M6.1');

      final base = await styled();
      expect(base.yellow, greaterThan(200), reason: 'text is not yellow');
      expect(base.blue, greaterThan(50), reason: 'outline is not blue');
      expect(base.magenta, 0);
      subtitleReport.pass('M6.4');
      expect(
        (await styled(size: 30)).box.height,
        lessThan(base.box.height * 0.7),
      );
      subtitleReport.pass('M6.2');
      expect((await styled(position: 50)).box.bottom, lessThan(base.box.top));
      subtitleReport.pass('M6.3');
      expect((await styled(outline: 0)).blue, 0);
      expect((await styled(outline: 4)).blue, greaterThan(base.blue));
      subtitleReport.pass('M6.5');

      await tools.setEnabled(false);
      final restored = await drawn();
      expect(restored.box, plain.box);
      expect(restored.count, plain.count);
      expect(restored.yellow, 0);
      subtitleReport.pass('M6.7');

      expect((await drawn(subtitles: false)).count, 0);
      final saved = await service.screenshot(format: 'image/png');
      expect((await _Drawn.of(saved!)).count, 0);
      subtitleReport.pass('M6.8');

      final image = p.join(dir.path, 'image.sup');
      File(image).writeAsBytesSync(_pgsBox());
      await service.addExternalSubtitle(image);
      late _Drawn box;
      await until(() async {
        box = await drawn();
        return box.box.height > 0 && box.box != plain.box;
      });
      // Scaled from its 320x180 canvas to the 640x360 video.
      expect(box.box.left, closeTo(256, 4));
      expect(box.box.top, closeTo(280, 4));
      expect(box.box.width, closeTo(128, 8));
      expect(box.box.height, closeTo(32, 8));
      subtitleReport.pass('M6.6');
    });
  });
}

/// The pixels of a screenshot that differ from the grey test video.
class _Drawn {
  _Drawn(this.box, this.count, this.yellow, this.blue, this.magenta);

  final Rect box;
  final int count;
  final int yellow;
  final int blue;
  final int magenta;

  static Future<_Drawn> of(Uint8List png) async {
    final image = await decodeImageFromList(png);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    var box = Rect.zero;
    var count = 0, yellow = 0, blue = 0, magenta = 0;
    for (var i = 0; i < bytes.length; i += 4) {
      final (r, g, b) = (bytes[i], bytes[i + 1], bytes[i + 2]);
      if ([r, g, b].every((c) => (c - 128).abs() < 24)) continue;
      final pixel = i ~/ 4;
      final at = Rect.fromLTWH(
        (pixel % image.width).toDouble(),
        (pixel ~/ image.width).toDouble(),
        1,
        1,
      );
      box = count == 0 ? at : box.expandToInclude(at);
      count++;
      if (r > 200 && g > 200 && b < 60) yellow++;
      if (r < 60 && g < 60 && b > 200) blue++;
      if (r > 200 && g < 60 && b > 200) magenta++;
    }
    image.dispose();
    return _Drawn(box, count, yellow, blue, magenta);
  }
}

/// A PGS image subtitle: a white 64x16 box at (128, 140) of a 320x180 canvas,
/// shown from 0 to 5 s.
Uint8List _pgsBox() {
  final out = BytesBuilder();
  void segment(int type, int seconds, List<int> body) {
    out
      ..add('PG'.codeUnits)
      ..add((ByteData(8)..setUint32(0, seconds * 90000)).buffer.asUint8List())
      ..addByte(type)
      ..add([body.length >> 8, body.length & 0xff])
      ..add(body);
  }

  const canvas = [1, 64, 0, 180, 16, 0];
  const window = [1, 0, 0, 128, 0, 140, 0, 64, 0, 16];
  // Every row: a run of 64 pixels in color 1, then the end of the line.
  final rows = [
    for (var y = 0; y < 16; y++) ...[0, 0xc0, 64, 1, 0, 0],
  ];
  const place = [0, 0, 0, 0, 0, 128, 0, 140];
  segment(0x16, 0, [...canvas, 0, 0x80, 0, 0, 1, ...place]);
  segment(0x17, 0, window);
  segment(0x14, 0, [0, 0, 1, 235, 128, 128, 255]);
  segment(0x15, 0, [
    ...[0, 0, 0, 0xc0, 0, 0, rows.length + 4, 0, 64, 0, 16],
    ...rows,
  ]);
  segment(0x80, 0, const []);
  segment(0x16, 5, [...canvas, 1, 0, 0, 0, 0]);
  segment(0x17, 5, window);
  segment(0x80, 5, const []);
  return out.takeBytes();
}

/// Builds a minimal 25 fps AVI of grey 24-bit RGB frames (no index).
Uint8List _rawAvi({
  required int width,
  required int height,
  required int frames,
}) {
  final rowBytes = (width * 3 + 3) & ~3;
  final frameBytes = rowBytes * height;
  final out = BytesBuilder();
  void fourcc(String s) => out.add(s.codeUnits);
  void u32(int v) => out.add(
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List(),
  );
  void u16(int v) => out.add(
    (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List(),
  );

  const avihSize = 56;
  const strhSize = 56;
  const strfSize = 40;
  const strlSize = 4 + (8 + strhSize) + (8 + strfSize);
  const hdrlSize = 4 + (8 + avihSize) + (8 + strlSize);
  final moviSize = 4 + frames * (8 + frameBytes);
  final riffSize = 4 + (8 + hdrlSize) + (8 + moviSize);

  fourcc('RIFF');
  u32(riffSize);
  fourcc('AVI ');
  fourcc('LIST');
  u32(hdrlSize);
  fourcc('hdrl');
  fourcc('avih');
  u32(avihSize);
  u32(40000); // microseconds per frame
  u32(frameBytes * 25);
  u32(0);
  u32(0); // flags
  u32(frames);
  u32(0);
  u32(1); // streams
  u32(frameBytes);
  u32(width);
  u32(height);
  for (var i = 0; i < 4; i++) {
    u32(0);
  }
  fourcc('LIST');
  u32(strlSize);
  fourcc('strl');
  fourcc('strh');
  u32(strhSize);
  fourcc('vids');
  fourcc('DIB ');
  u32(0); // flags
  u16(0); // priority
  u16(0); // language
  u32(0); // initial frames
  u32(1); // scale
  u32(25); // rate
  u32(0); // start
  u32(frames);
  u32(frameBytes);
  u32(0xFFFFFFFF); // quality
  u32(0); // sample size
  u16(0);
  u16(0);
  u16(width);
  u16(height);
  fourcc('strf');
  u32(strfSize);
  u32(40);
  u32(width);
  u32(height);
  u16(1); // planes
  u16(24); // bits per pixel
  u32(0); // BI_RGB
  u32(frameBytes);
  u32(0);
  u32(0);
  u32(0);
  u32(0);
  fourcc('LIST');
  u32(moviSize);
  fourcc('movi');
  final frame = Uint8List(frameBytes)..fillRange(0, frameBytes, 128);
  for (var i = 0; i < frames; i++) {
    fourcc('00db');
    u32(frameBytes);
    out.add(frame);
  }
  return out.takeBytes();
}
