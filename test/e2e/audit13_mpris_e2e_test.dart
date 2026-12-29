import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/media_session_service.dart';

import '../support/audit13_report.dart';
import '../support/temp_dir_cleanup.dart';

/// Failure modes: `audit13_mpris.failures.md`.
final report = Audit13Report(
  'mpris',
  expectedIds: [
    for (var i = 1; i <= 5; i++) 'M44.$i',
    if (Platform.isLinux)
      for (var i = 6; i <= 14; i++) 'M44.$i',
  ],
);

const _player = 'org.mpris.MediaPlayer2.Player';
const _root = 'org.mpris.MediaPlayer2';
const _path = '/org/mpris/MediaPlayer2';
const _caps = ['CanPlay', 'CanPause', 'CanSeek', 'CanGoNext', 'CanGoPrevious'];

late DBusAddress _address;
Duration _now = Duration.zero;

DBusClient _client() {
  final client = DBusClient(_address);
  addTearDown(client.close);
  return client;
}

Future<void> _guard(Future<void> Function() body) {
  final done = Completer<void>();
  runZonedGuarded(() async {
    try {
      await body();
      if (!done.isCompleted) done.complete();
    } catch (e, st) {
      if (!done.isCompleted) done.completeError(e, st);
    }
  }, (_, _) {});
  return done.future;
}

Future<void> _rehome(DBusObject object, DBusClient bus) async {
  final previous = object.client;
  if (previous != null) {
    try {
      await previous.unregisterObject(object);
    } catch (_) {}
    object.client = null;
    try {
      await previous.close();
    } catch (_) {}
  }
  await bus.registerObject(object);
  await bus.requestName(
    'org.mpris.MediaPlayer2.${MediaSessionService.mprisBaseName}',
  );
}

Future<bool> _flag(DBusRemoteObject remote, String name) async =>
    (await remote.getProperty(_player, name)).asBoolean();

Future<void> _expectCaps(DBusRemoteObject remote, bool value) async {
  for (final name in _caps) {
    expect(await _flag(remote, name), value, reason: name);
  }
}

List<String> _changedCaps(Iterable<DBusPropertiesChangedSignal> signals) => [
  for (final signal in signals)
    if (signal.propertiesInterface == _player)
      for (final name in signal.changedProperties.keys)
        if (_caps.contains(name)) name,
];

Future<void> _awaitBus() =>
    Future<void>.delayed(const Duration(milliseconds: 30));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  test('M44.1 normal playback is not a seek', () {
    final seek = MprisSeekedPolicy();
    expect(
      seek.shouldEmitSeeked(
        position: Duration.zero,
        playing: true,
        now: Duration.zero,
      ),
      isFalse,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(milliseconds: 400),
        playing: true,
        now: const Duration(milliseconds: 400),
      ),
      isFalse,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(milliseconds: 800),
        playing: true,
        now: const Duration(milliseconds: 800),
      ),
      isFalse,
    );
    report.pass('M44.1');
  });

  test('M44.2 pause and resume are not a seek', () {
    final seek = MprisSeekedPolicy();
    seek.shouldEmitSeeked(
      position: const Duration(seconds: 10),
      playing: true,
      now: Duration.zero,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(seconds: 11),
        playing: false,
        now: const Duration(seconds: 1),
      ),
      isFalse,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(seconds: 11),
        playing: false,
        now: const Duration(seconds: 4),
      ),
      isFalse,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(seconds: 11),
        playing: true,
        now: const Duration(seconds: 4),
      ),
      isFalse,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(milliseconds: 11400),
        playing: true,
        now: const Duration(milliseconds: 4400),
      ),
      isFalse,
    );
    report.pass('M44.2');
  });

  test('M44.3 a rate change is not a seek', () {
    final seek = MprisSeekedPolicy();
    seek.shouldEmitSeeked(
      position: const Duration(seconds: 10),
      playing: true,
      now: Duration.zero,
    );
    seek.noteRate(2, const Duration(seconds: 1));
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(seconds: 13),
        playing: true,
        now: const Duration(seconds: 2),
      ),
      isFalse,
    );
    report.pass('M44.3');
  });

  test('M44.4 a jump over about 1 s is a seek, once', () {
    final seek = MprisSeekedPolicy();
    seek.shouldEmitSeeked(
      position: const Duration(seconds: 5),
      playing: true,
      now: Duration.zero,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(seconds: 6),
        playing: true,
        now: const Duration(milliseconds: 500),
      ),
      isFalse,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(seconds: 40),
        playing: true,
        now: const Duration(milliseconds: 900),
      ),
      isTrue,
    );
    expect(
      seek.shouldEmitSeeked(
        position: const Duration(milliseconds: 40400),
        playing: true,
        now: const Duration(milliseconds: 1300),
      ),
      isFalse,
    );

    final paused = MprisSeekedPolicy();
    paused.shouldEmitSeeked(
      position: const Duration(seconds: 8),
      playing: false,
      now: Duration.zero,
    );
    expect(
      paused.shouldEmitSeeked(
        position: const Duration(seconds: 20),
        playing: false,
        now: const Duration(seconds: 2),
      ),
      isTrue,
    );
    report.pass('M44.4');
  });

  test('M44.5 a new track is not a seek', () {
    final seek = MprisSeekedPolicy();
    seek.shouldEmitSeeked(
      position: const Duration(seconds: 90),
      playing: true,
      now: Duration.zero,
    );
    seek.reset();
    expect(
      seek.shouldEmitSeeked(
        position: Duration.zero,
        playing: true,
        now: const Duration(seconds: 1),
      ),
      isFalse,
    );
    report.pass('M44.5');
  });

  if (!Platform.isLinux) return;

  group('linux', () {
    late MediaSessionService svc;
    late DBusRemoteObject remote;
    late List<DBusPropertiesChangedSignal> props;
    late List<int> seeked;

    setUp(() async {
      final dir = Directory.systemTemp.createTempSync('dacx-mpris-');
      final server = DBusServer();
      _address = await server.listenAddress(DBusAddress.unix(dir: dir));
      addTearDown(() async {
        await server.close();
        await deleteTempDir(dir);
      });

      _now = Duration.zero;
      MediaSessionService.debugMprisNow = () => _now;
      addTearDown(() => MediaSessionService.debugMprisNow = null);

      svc = MediaSessionService(
        debugLog: DebugLogService(isEnabled: () => false),
      );
      addTearDown(svc.dispose);

      await _guard(() async {
        svc.debugStartMprisAdapter(enabled: true);
        final object = svc.debugMprisObject!;
        final bus = _client();
        await _rehome(object, bus);
      });

      final reader = _client();
      remote = DBusRemoteObject(
        reader,
        name: 'org.mpris.MediaPlayer2.${MediaSessionService.mprisBaseName}',
        path: DBusObjectPath(_path),
      );
      props = [];
      seeked = [];
      final propSub = remote.propertiesChanged.listen(props.add);
      addTearDown(propSub.cancel);
      final seekSub = DBusRemoteObjectSignalStream(
        object: remote,
        interface: _player,
        name: 'Seeked',
        signature: DBusSignature('x'),
      ).listen((signal) => seeked.add(signal.values.first.asInt64()));
      addTearDown(seekSub.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    Future<void> publish({String id = 'song'}) => svc.updateMetadata(
      title: 'Song',
      duration: const Duration(minutes: 3),
      trackIdentity: id,
    );

    test('M44.6 nothing loaded leaves transport caps false', () async {
      await _expectCaps(remote, false);
      expect((await remote.getProperty(_root, 'CanQuit')).asBoolean(), isTrue);
      expect((await remote.getProperty(_root, 'CanRaise')).asBoolean(), isTrue);
      report.pass('M44.6');
    });

    test('M44.7 publishing a track sets caps and signals the change', () async {
      props.clear();
      await publish();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _expectCaps(remote, true);
      expect(_changedCaps(props), containsAll(_caps));
      report.pass('M44.7');
    });

    test('M44.8 a second publish does not resignal unchanged caps', () async {
      await publish();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      props.clear();
      await publish();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(_changedCaps(props), isEmpty);
      await _expectCaps(remote, true);
      report.pass('M44.8');
    });

    test('M44.9 clear drops the transport caps', () async {
      await publish();
      await svc.clear();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _expectCaps(remote, false);
      report.pass('M44.9');
    });

    test('M44.10 disabling controls drops the transport caps', () async {
      await publish();
      await svc.setEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _expectCaps(remote, false);
      report.pass('M44.10');
    });

    test('M44.11 re-enable waits for the next published metadata', () async {
      await publish();
      await svc.setEnabled(false);
      await svc.setEnabled(true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _expectCaps(remote, false);
      await publish();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _expectCaps(remote, true);
      report.pass('M44.11');
    });

    test('M44.12 a seek emits Seeked once', () async {
      await publish();
      await svc.updatePosition(const Duration(seconds: 5), playing: true);
      await _awaitBus();
      seeked.clear();
      _now = const Duration(milliseconds: 200);
      await svc.updatePosition(const Duration(seconds: 40), playing: true);
      await _awaitBus();
      expect(seeked, [const Duration(seconds: 40).inMicroseconds]);
      _now = const Duration(milliseconds: 600);
      await svc.updatePosition(
        const Duration(milliseconds: 40400),
        playing: true,
      );
      await _awaitBus();
      expect(seeked, [const Duration(seconds: 40).inMicroseconds]);

      seeked.clear();
      await svc.updatePosition(const Duration(seconds: 12), playing: false);
      await _awaitBus();
      expect(seeked, [const Duration(seconds: 12).inMicroseconds]);
      _now = const Duration(seconds: 2);
      await svc.updatePosition(const Duration(seconds: 50), playing: false);
      await _awaitBus();
      expect(seeked, [
        const Duration(seconds: 12).inMicroseconds,
        const Duration(seconds: 50).inMicroseconds,
      ]);
      report.pass('M44.12');
    });

    test(
      'M44.13 playback, pause, resume and rate do not emit Seeked',
      () async {
        await publish();
        await svc.updateRate(1);
        await svc.updatePosition(Duration.zero, playing: true);
        await _awaitBus();
        seeked.clear();
        _now = const Duration(milliseconds: 400);
        await svc.updatePosition(
          const Duration(milliseconds: 400),
          playing: true,
        );
        await svc.updatePosition(
          const Duration(milliseconds: 400),
          playing: false,
        );
        _now = const Duration(seconds: 2);
        await svc.updatePosition(
          const Duration(milliseconds: 400),
          playing: true,
        );
        await svc.updateRate(2);
        _now = const Duration(milliseconds: 2400);
        await svc.updatePosition(
          const Duration(milliseconds: 1200),
          playing: true,
        );
        await _awaitBus();
        expect(seeked, isEmpty);
        report.pass('M44.13');
      },
    );

    test('M44.14 a new track does not emit Seeked', () async {
      await publish(id: 'one');
      await svc.updatePosition(const Duration(seconds: 90), playing: true);
      await _awaitBus();
      seeked.clear();
      _now = const Duration(seconds: 1);
      await publish(id: 'two');
      await svc.updatePosition(Duration.zero, playing: true);
      await _awaitBus();
      expect(seeked, isEmpty);
      report.pass('M44.14');
    });
  });
}
