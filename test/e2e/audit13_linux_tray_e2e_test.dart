import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/services/linux_tray_host.dart';

import '../support/audit13_report.dart';
import '../support/fake_tray_watcher.dart';
import '../support/temp_dir_cleanup.dart';

/// Failure modes: `audit13_linux_tray.failures.md`. The real window and tray
/// plugin: `integration_test/linux_tray_e2e_test.dart`.
final report = Audit13Report(
  'linux-tray',
  expectedIds: [for (var i = 1; i <= 5; i++) 'M30.$i'],
);

late DBusAddress _address;

DBusClient _client() {
  final client = DBusClient(_address);
  addTearDown(client.close);
  return client;
}

Future<DBusClient> _watcher({required bool hostRegistered}) async {
  final client = _client();
  await client.registerObject(FakeTrayWatcher(hostRegistered: hostRegistered));
  await client.requestName(FakeTrayWatcher.name);
  return client;
}

Future<void> _icon() =>
    _client().requestName('org.kde.StatusNotifierItem-$pid-1');

Future<bool> _shows() => LinuxTrayHost.showsIcon(connect: _client);

void main() {
  if (!Platform.isLinux) return;
  tearDownAll(report.write);

  group('desktop', () {
    setUp(() async {
      final dir = Directory.systemTemp.createTempSync('dacx-bus-');
      final server = DBusServer();
      _address = await server.listenAddress(DBusAddress.unix(dir: dir));
      addTearDown(() async {
        await server.close();
        await deleteTempDir(dir);
      });
    });

    test('M30.1 without a tray', () async {
      await _icon();
      expect(await _shows(), isFalse);
      report.pass('M30.1');
    });

    test('M30.2 with a tray service that nothing shows', () async {
      await _icon();
      await _watcher(hostRegistered: false);
      expect(await _shows(), isFalse);
      report.pass('M30.2');
    });

    test('M30.3 with a tray that refused the icon', () async {
      await _watcher(hostRegistered: true);
      // Another app has an icon there.
      await _client().requestName('org.kde.StatusNotifierItem-${pid}0-1');
      expect(await _shows(), isFalse);
      report.pass('M30.3');
    });

    test('M30.5 with a working tray', () async {
      await _icon();
      await _watcher(hostRegistered: true);
      expect(await _shows(), isTrue);
      report.pass('M30.5');
    });
  });

  test('M30.4 without a session bus', () async {
    final dir = Directory.systemTemp.createTempSync('dacx-bus-');
    addTearDown(() => deleteTempDir(dir));
    _address = DBusAddress.unix(path: '${dir.path}/none');
    expect(await _shows(), isFalse);

    // This one accepts the connection and never answers.
    final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(silent.close);
    silent.listen((_) {});
    _address = DBusAddress.tcp('127.0.0.1', port: silent.port);
    final clock = Stopwatch()..start();
    expect(await _shows(), isFalse);
    expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    report.pass('M30.4');
  });
}
