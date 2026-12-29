import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/playback/media_reference_policy.dart';

import '../support/audit13_report.dart';

/// The rules. What the engine does with them, and M21.4 to M21.9, M21.13 and
/// M21.15, is in `integration_test/libmpv_contract_test.dart`.
final report = Audit13Report(
  'media-references',
  expectedIds: const [
    'M21.1',
    'M21.2',
    'M21.3',
    'M21.6',
    'M21.10',
    'M21.11',
    'M21.12',
    'M21.14',
    'M21.16',
    'M21.17',
  ],
);

const _share = r'\\attacker\share\x.ts';
const _matroska = [0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x02];

String _hls(String entry, {String tags = ''}) =>
    '#EXTM3U\n#EXT-X-TARGETDURATION:4\n$tags#EXTINF:4,\n$entry\n#EXT-X-ENDLIST\n';

String _master(String variant) =>
    '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\n$variant\n';

void main() {
  tearDownAll(report.write);

  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('dacx-references-'));
  tearDown(() => dir.deleteSync(recursive: true));

  String write(String name, Object content) {
    final file = File(p.join(dir.path, name))
      ..parent.createSync(recursive: true);
    file.writeAsBytesSync(
      content is String ? utf8.encode(content) : content as List<int>,
    );
    return file.path;
  }

  Future<MediaReferences> inspect(String name, Object content) =>
      MediaReferencePolicy.inspect(write(name, content));

  test('M21.1 text files that name other files get no access', () async {
    for (final text in [
      '# mpv EDL v0\n$_share,0,2\n',
      'FILE "$_share" WAVE\n  TRACK 01 AUDIO\n',
      '[Reference]\nRef1=$_share\n',
      '[InternetShortcut]\nURL=file://attacker/share/x\n',
      '\uFEFF[Reference]\nRef1=$_share\n',
      'anything else',
      '',
    ]) {
      expect(await inspect('film.mp4', text), MediaReferences.none);
    }
    expect(
      await MediaReferencePolicy.inspect(p.join(dir.path, 'missing.mp4')),
      MediaReferences.none,
    );
    report.pass('M21.1');
  });

  test('M21.2 playlists that name a share are refused', () async {
    for (final address in [
      _share,
      '//attacker/share/x.ts',
      r'/\attacker\share\x.ts',
      ' $_share',
      r'\\?\UNC\attacker\share\x.ts',
      r'\\.\pipe\x',
      'file://attacker/share/x.ts',
      'FILE:////attacker/share/x.ts',
      'crypto+file://attacker/share/x.ts',
      'data:application/x-mpegurl,%23EXTM3U',
      'smb://attacker/share/x.ts',
    ]) {
      for (final text in [
        _hls(address),
        _hls('a.ts', tags: '#EXT-X-MAP:URI="$address"\n'),
        _hls('a.ts', tags: '#EXT-X-KEY:METHOD=AES-128,URI="$address"\n'),
        _hls('a.ts', tags: '#EXT-X-KEY:METHOD=AES-128,uri = "$address"\n'),
        '${_master('v.m3u8')}#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="$address"\n',
        _master(address),
        _hls(address).replaceAll('\n', '\r\n'),
        '\uFEFF${_hls(address)}',
      ]) {
        expect(
          await inspect('film.m3u8', text),
          MediaReferences.unsafe,
          reason: text,
        );
        expect(await inspect('film.mp4', text), MediaReferences.unsafe);
      }
    }
    // Attribute without quotes.
    expect(
      await inspect(
        'film.m3u8',
        _hls('a.ts', tags: '#EXT-X-MAP:URI=$_share\n'),
      ),
      MediaReferences.unsafe,
    );
    report.pass('M21.2');
  });

  test('M21.3 playlists hidden in other local files are found', () async {
    final evil = _hls(_share);
    for (final (name, content) in [
      ('nested.ts', evil),
      ('nested.mp4', '\uFEFF$evil'),
      (' #nested.ts', evil),
      ('nested.ts', _hls('deeper.ts')),
    ]) {
      write('deeper.ts', evil);
      write(name, content);
      expect(
        await inspect('film.m3u8', _hls(name)),
        MediaReferences.unsafe,
        reason: name,
      );
    }
    write('cut.ts', evil);
    for (final name in ['cut.ts#part', 'cut.ts?part=1']) {
      expect(await inspect('film.m3u8', _hls(name)), MediaReferences.unsafe);
    }
    write('sub/variant.m3u8', evil.replaceFirst('#EXTM3U\n', ''));
    expect(
      await inspect('film.m3u8', _master('sub/variant.m3u8')),
      MediaReferences.unsafe,
    );
    expect(
      await inspect(
        'film.m3u8',
        '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="sub/variant.m3u8"\n',
      ),
      MediaReferences.unsafe,
    );
    report.pass('M21.3');
  });

  test('M21.6 crafted files next to the film take the access away', () async {
    final film = write('film.mkv', _matroska);
    final list = write('list.m3u8', _hls('a.ts'));
    expect(await MediaReferencePolicy.inspect(film), MediaReferences.local);
    for (final name in ['film.srt', 'Film.en.ass', 'cover.jpg']) {
      final beside = write(name, '# mpv EDL v0\n$_share,0,2\n');
      expect(
        await MediaReferencePolicy.inspect(film),
        MediaReferences.none,
        reason: name,
      );
      File(beside).deleteSync();
    }
    write('list.srt', '[Reference]\nRef1=$_share\n');
    expect(await MediaReferencePolicy.inspect(list), MediaReferences.unsafe);
    report.pass('M21.6');
  });

  test('M21.10 M21.11 normal files next to a film change nothing', () async {
    final film = write('film.mkv', _matroska);
    write('film.srt', '1\n00:00:00,000 --> 00:00:03,000\nHi\n');
    write('film.idx', '# VobSub index file, v7\n');
    write('film.ass', '[Script Info]\nTitle: x\n');
    write('film.vtt', 'WEBVTT\n');
    write('film.jpg', [0xFF, 0xD8, 0xFF]);
    write('film.url', '[InternetShortcut]\nURL=https://example.com\n');
    write('film.cue', 'FILE "film.mkv" WAVE\n');
    write('other.srt', '# mpv EDL v0\n');
    expect(await MediaReferencePolicy.inspect(film), MediaReferences.local);
    report.pass('M21.11');
    expect(
      await inspect('song.mp3', [0x49, 0x44, 0x33, 0x04]),
      MediaReferences.none,
    );
    report.pass('M21.10');
  });

  test('M21.16 tags that the engine never reads do not count', () async {
    for (final tag in [
      '#EXT-X-DATERANGE:ID="ad",X-ASSET-URI="https://example.com/ad.m3u8"',
      '#EXT-X-SESSION-DATA:DATA-ID="title",URI="https://example.com/t.json"',
      '#EXT-X-CONTENT-STEERING:SERVER-URI="https://example.com/s"',
      '# made from URI=https://example.com/a.m3u8',
    ]) {
      expect(
        await inspect('film.m3u8', _hls('seg.ts', tags: '$tag\n')),
        MediaReferences.local,
        reason: tag,
      );
    }
    for (final tag in ['KEY:METHOD=AES-128,', 'MAP:', 'NEW-TAG:', 'PART:']) {
      expect(
        await inspect(
          'film.m3u8',
          _hls('seg.ts', tags: '#EXT-X-${tag}URI="https://example.com/x"\n'),
        ),
        MediaReferences.unsafe,
        reason: tag,
      );
    }
    report.pass('M21.16');
  });

  test('M21.17 plain text next to the media does not count', () async {
    final film = write('film.mkv', _matroska);
    final list = write('list.m3u8', _hls('seg0.ts'));
    write('film.txt', 'Title of the film\n');
    write('film.nfo', 'Title of the film\n');
    write('list.txt', "file 'seg0.ts'\n");
    expect(await MediaReferencePolicy.inspect(film), MediaReferences.local);
    expect(await MediaReferencePolicy.inspect(list), MediaReferences.local);
    report.pass('M21.17');
  });

  test('M21.12 normal local playlists keep what they need', () async {
    write('v/seg.ts', [0x47, 0x40]);
    write('v/index.m3u8', _hls('seg.ts'));
    final local = [
      _hls('seg.ts'),
      _hls('missing.ts'),
      _hls('v/seg.ts', tags: '#EXT-X-KEY:METHOD=AES-128,URI="k.key"\n'),
      _hls('v/seg.ts', tags: '#EXT-X-MAP:URI="init.mp4",BYTERANGE="7@0"\n'),
      _hls(r'C:\films\seg.ts'),
      _master('v/index.m3u8'),
    ];
    for (final text in local) {
      expect(
        await inspect('film.m3u8', text),
        MediaReferences.local,
        reason: text,
      );
    }
    for (final text in [
      _hls('https://example.com/a.ts?token=1'),
      _master('HTTP://example.com/index.m3u8'),
    ]) {
      expect(await inspect('film.m3u8', text), MediaReferences.web);
    }
    expect(
      await inspect('film.m3u8', '${_hls('seg.ts')}https://example.com/a.ts\n'),
      MediaReferences.unsafe,
      reason: 'mixed',
    );
    expect(
      await MediaReferencePolicy.inspect('https://example.com/a.m3u8'),
      MediaReferences.web,
    );
    report.pass('M21.12');
  });

  test('M21.14 playlists in a circle or without end are handled', () async {
    write('a.m3u8', _master('b.m3u8'));
    write('b.m3u8', _master('a.m3u8'));
    expect(
      await MediaReferencePolicy.inspect(p.join(dir.path, 'a.m3u8')),
      MediaReferences.local,
    );
    for (var i = 0; i < 100; i++) {
      write('n$i.m3u8', _master('n${i + 1}.m3u8'));
    }
    expect(
      await MediaReferencePolicy.inspect(p.join(dir.path, 'n0.m3u8')),
      MediaReferences.unsafe,
    );
    final clock = Stopwatch()..start();
    final long = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:4\n');
    for (var i = 0; i < 5000; i++) {
      long.write('#EXTINF:4,\nseg$i.ts\n');
    }
    expect(await inspect('long.m3u8', '$long'), MediaReferences.local);
    expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
    report.pass('M21.14');
  });
}
