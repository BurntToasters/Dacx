import 'dart:async';

import 'package:dacx/services/app_exit_hooks.dart';
import 'package:dacx/services/resume_position_store.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../support/audit9_report.dart';

const _debounce = Duration(milliseconds: 800);
const _resumeKey = 'resume_positions_v2';

class _Write {
  _Write(this.key, this.value);

  final String key;
  final Object? value;
  final gate = Completer<void>();

  void complete() => gate.complete();
  void fail() => gate.completeError(StateError('controlled platform failure'));
}

/// Cache writes still happen in SharedPreferences itself; only durable backend
/// completion is gated, so an unjoined/overlapping save cannot hide in the cache.
class _GatedStore extends InMemorySharedPreferencesStore {
  _GatedStore()
    : super.withData({
        'flutter.settings_schema_version': SettingsService.currentSchemaVersion,
      });

  final writes = <_Write>[];
  bool gated = true;

  Future<void> _wait(String key, Object? value) async {
    if (!gated) return;
    final write = _Write(key.replaceFirst('flutter.', ''), value);
    writes.add(write);
    await write.gate.future;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    await _wait(key, value);
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    await _wait(key, null);
    return super.remove(key);
  }

  void unblockAll() {
    gated = false;
    for (final write in writes) {
      if (!write.gate.isCompleted) write.complete();
    }
  }
}

Future<({SettingsService settings, _GatedStore store})> _make() async {
  final store = _GatedStore();
  SharedPreferencesStorePlatform.instance = store;
  SharedPreferences.resetStatic();
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsService(prefs);
  addTearDown(() async {
    store.unblockAll();
    await settings.flushPendingWrites();
    settings.dispose();
  });
  return (settings: settings, store: store);
}

Future<SettingsService> _reopen() async {
  SharedPreferences.resetStatic();
  final settings = SettingsService(await SharedPreferences.getInstance());
  addTearDown(settings.dispose);
  return settings;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final report = Audit9Report(
    'release-settings-flush',
    expectedIds: ['F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8'],
  );
  tearDownAll(report.write);

  late SharedPreferencesStorePlatform previousStore;
  setUp(() => previousStore = SharedPreferencesStorePlatform.instance);
  tearDown(() {
    SharedPreferencesStorePlatform.instance = previousStore;
    SharedPreferences.resetStatic();
  });

  test('F1 quit joins timer-started mixed-type settings writes', () async {
    final env = await _make();
    fakeAsync((async) {
      env.settings.volume = 31;
      env.settings.subtitleFontSize = 48;
      env.settings.eqPreset = 'rock';
      async.elapse(_debounce);
      expect(env.store.writes, hasLength(3));

      var quitDone = false;
      unawaited(AppExitHooks.runAll().then((_) => quitDone = true));
      async.flushMicrotasks();
      expect(quitDone, isFalse, reason: 'quit must join timer-started writes');
      env.store.writes[0].complete();
      env.store.writes[1].complete();
      async.flushMicrotasks();
      expect(quitDone, isFalse, reason: 'every write in the batch must finish');
      env.store.writes[2].complete();
      async.flushMicrotasks();
      expect(quitDone, isTrue);
      async.elapse(_debounce);
      expect(env.store.writes, hasLength(3));
    });
    final reopened = await _reopen();
    expect(reopened.volume, 31);
    expect(reopened.subtitleFontSize, 48);
    expect(reopened.eqPreset, 'rock');
    report.pass('F1');
  });

  test(
    'F2 concurrent flushes serialize/coalesce behind the old batch',
    () async {
      final env = await _make();
      fakeAsync((async) {
        env.settings.volume = 21;
        async.elapse(_debounce);
        env.settings.volume = 42;
        env.settings.volume = 63;
        var completed = 0;
        unawaited(env.settings.flushPendingWrites().then((_) => completed++));
        unawaited(env.settings.flushPendingWrites().then((_) => completed++));
        async.flushMicrotasks();
        expect(
          env.store.writes,
          hasLength(1),
          reason: 'no overlapping batches',
        );
        expect(completed, 0);
        env.store.writes[0].complete();
        async.flushMicrotasks();
        expect(env.store.writes, hasLength(2));
        expect(env.store.writes[1].value, 63.0);
        expect(completed, 0);
        env.store.writes[1].complete();
        async.flushMicrotasks();
        expect(completed, 2);
        async.elapse(_debounce);
        expect(env.store.writes, hasLength(2));
      });
      expect((await _reopen()).volume, 63);
      report.pass('F2');
    },
  );

  test('F3 original flush drains settings changed while awaiting', () async {
    final env = await _make();
    fakeAsync((async) {
      env.settings.volume = 12;
      var done = false;
      unawaited(env.settings.flushPendingWrites().then((_) => done = true));
      async.flushMicrotasks();
      env.settings.volume = 76;
      expect(env.settings.volume, 76);
      env.store.writes[0].complete();
      async.flushMicrotasks();
      expect(done, isFalse);
      expect(env.store.writes, hasLength(2));
      expect(env.store.writes[1].value, 76.0);
      env.store.writes[1].complete();
      async.flushMicrotasks();
      expect(done, isTrue);
      async.elapse(_debounce);
      expect(env.store.writes, hasLength(2));
    });
    expect((await _reopen()).volume, 76);
    report.pass('F3');
  });

  test(
    'F4 platform failure does not strand newer or subsequent writes',
    () async {
      final env = await _make();
      fakeAsync((async) {
        env.settings.volume = 17;
        var done = false;
        unawaited(env.settings.flushPendingWrites().then((_) => done = true));
        async.flushMicrotasks();
        env.settings.volume = 71;
        env.store.writes[0].fail();
        async.flushMicrotasks();
        expect(done, isFalse);
        expect(env.store.writes, hasLength(2));
        env.store.writes[1].complete();
        async.flushMicrotasks();
        expect(done, isTrue);

        env.settings.volume = 83;
        done = false;
        unawaited(env.settings.flushPendingWrites().then((_) => done = true));
        async.flushMicrotasks();
        expect(env.store.writes, hasLength(3));
        env.store.writes[2].complete();
        async.flushMicrotasks();
        expect(done, isTrue);
      });
      expect((await _reopen()).volume, 83);
      report.pass('F4');
    },
  );

  test('F5 idle flush is write-free and debounce remains 800 ms', () async {
    final env = await _make();
    fakeAsync((async) {
      var done = false;
      unawaited(env.settings.flushPendingWrites().then((_) => done = true));
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(env.store.writes, isEmpty);
      env.settings.volume = 32;
      async.elapse(const Duration(milliseconds: 799));
      expect(env.store.writes, isEmpty);
      async.elapse(const Duration(milliseconds: 1));
      expect(env.store.writes, hasLength(1));
      env.store.writes.single.complete();
      async.flushMicrotasks();
      unawaited(env.settings.flushPendingWrites());
      async.flushMicrotasks();
      expect(env.store.writes, hasLength(1));
    });
    report.pass('F5');
  });

  test('F6 quit joins a timer-started resume save without resaving', () async {
    final env = await _make();
    fakeAsync((async) {
      env.settings.saveResumePosition('/media/one.mp4', 45000);
      async.elapse(_debounce);
      expect(env.store.writes.single.key, _resumeKey);
      var done = false;
      unawaited(AppExitHooks.runAll().then((_) => done = true));
      async.flushMicrotasks();
      expect(done, isFalse);
      expect(env.store.writes, hasLength(1));
      env.store.writes.single.complete();
      async.flushMicrotasks();
      expect(done, isTrue);
      unawaited(env.settings.flushPendingWrites());
      async.flushMicrotasks();
      expect(env.store.writes, hasLength(1));
    });
    expect((await _reopen()).resumePositionFor('/media/one.mp4'), 45000);
    report.pass('F6');
  });

  test('F7 resume flush drains newer updates and removals serially', () async {
    final env = await _make();
    fakeAsync((async) {
      env.settings.saveResumePosition('/media/old.mp4', 45000);
      var done = false;
      unawaited(env.settings.flushResumePositions().then((_) => done = true));
      async.flushMicrotasks();
      env.settings.saveResumePosition('/media/old.mp4', null);
      env.settings.saveResumePosition('/media/latest.mp4', 61000);
      // Let the newer timer fire while the first save is still blocked.
      async.elapse(_debounce);
      expect(env.store.writes, hasLength(1));
      env.store.writes.single.complete();
      async.flushMicrotasks();
      expect(done, isFalse);
      expect(env.store.writes, hasLength(2));
      final entries = ResumePositionStore.decode(
        env.store.writes[1].value! as String,
      );
      expect(entries.keys, ['/media/latest.mp4']);
      expect(entries.values.single.positionMs, 61000);
      env.store.writes[1].complete();
      async.flushMicrotasks();
      expect(done, isTrue);
    });
    final reopened = await _reopen();
    expect(reopened.resumePositionFor('/media/old.mp4'), isNull);
    expect(reopened.resumePositionFor('/media/latest.mp4'), 61000);
    report.pass('F7');
  });

  test(
    'F8 quit drains settings queued while awaiting the resume lane',
    () async {
      final env = await _make();
      fakeAsync((async) {
        env.settings.saveResumePosition('/media/one.mp4', 45000);
        var done = false;
        unawaited(AppExitHooks.runAll().then((_) => done = true));
        async.flushMicrotasks();
        expect(env.store.writes.single.key, _resumeKey);
        env.settings.volume = 64;
        env.store.writes.single.complete();
        async.flushMicrotasks();
        expect(done, isFalse);
        expect(env.store.writes, hasLength(2));
        expect(env.store.writes[1].key, 'playback_volume');
        env.store.writes[1].complete();
        async.flushMicrotasks();
        expect(done, isTrue);
        async.elapse(_debounce);
        expect(env.store.writes, hasLength(2));
      });
      expect((await _reopen()).volume, 64);
      report.pass('F8');
    },
  );
}
