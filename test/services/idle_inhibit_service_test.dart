import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/services/idle_inhibit_service.dart';

void main() {
  group('IdleInhibitService', () {
    test('mprisDesktopEntry is non-empty', () {
      final entry = IdleInhibitService.mprisDesktopEntry();
      expect(entry, isNotEmpty);
    });

    test('setIdleInhibitMethod constant is frozen', () {
      expect(IdleInhibitService.setIdleInhibitMethod, 'setIdleInhibit');
    });

    test('Linux D-Bus Inhibit reply shape is uint32 cookie', () async {
      final response = DBusMethodSuccessResponse(const [DBusUint32(7)]);
      expect(response.returnValues.single.asUint32(), 7);
      expect(DBusSignature('u'), response.returnValues.single.signature);
    });
  });
}
