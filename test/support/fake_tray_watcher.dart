import 'package:dbus/dbus.dart';

/// Stands in for the desktop service that collects tray icons.
class FakeTrayWatcher extends DBusObject {
  FakeTrayWatcher({required this.hostRegistered})
    : super(DBusObjectPath('/StatusNotifierWatcher'));

  static const name = 'org.kde.StatusNotifierWatcher';

  /// Whether something, such as a panel, shows the icons.
  final bool hostRegistered;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async =>
      call.name == 'RegisterStatusNotifierItem'
      ? DBusMethodSuccessResponse()
      : DBusMethodErrorResponse.unknownMethod();

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async =>
      name == 'IsStatusNotifierHostRegistered'
      ? DBusGetPropertyResponse(DBusBoolean(hostRegistered))
      : DBusMethodErrorResponse.unknownProperty();
}
