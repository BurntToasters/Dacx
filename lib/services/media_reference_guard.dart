import 'package:media_kit/media_kit.dart';

import '../playback/media_reference_policy.dart';

/// Applies [MediaReferencePolicy] to one engine. The engine options belong to
/// a single file, so they are set again each time the engine loads one.
class MediaReferenceGuard {
  MediaReferenceGuard(Player player) {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    _engine = platform;
    platform.onLoadHooks.add(_apply);
  }

  static const _follow = 'access-references';
  static const _streamOptions = 'demuxer-lavf-o';

  NativePlayer? _engine;
  MediaReferences _references = MediaReferences.none;

  /// Checks [uri] before it is opened. Throws when it must not be opened.
  Future<void> prepare(String uri) async {
    final references = await MediaReferencePolicy.inspect(uri);
    if (references == MediaReferences.unsafe) {
      throw ArgumentError.value(uri, 'uri', 'Unsafe address in playlist');
    }
    _references = references;
  }

  /// Runs [add], which attaches a file to the current one. An attached file
  /// never follows addresses, whatever the current one may do.
  Future<T> whileAttaching<T>(Future<T> Function() add) async {
    if (_references == MediaReferences.none) return add();
    await _set(_follow, 'no');
    await _set(_streamOptions, _options(files: true));
    try {
      return await add();
    } finally {
      await _set(_follow, 'yes');
      await _apply();
    }
  }

  Future<void> _apply() async {
    switch (_references) {
      case MediaReferences.none:
      case MediaReferences.unsafe:
        await _set(_follow, 'no');
      case MediaReferences.web:
        await _set(_streamOptions, _options(files: false));
      case MediaReferences.local:
        break;
    }
  }

  /// The options media_kit starts the engine with. Keep in step with
  /// `NativePlayer`; the engine contract test compares them (M21.15).
  String _options({required bool files}) {
    final protocols = _engine!.configuration.protocolWhitelist.where(
      (name) => files || name != 'file',
    );
    return 'seg_max_retry=5,strict=experimental,allowed_extensions=ALL,'
        'protocol_whitelist=[${protocols.join(',')}]';
  }

  /// The engine waits for the load hook, so this must not wait for the engine.
  Future<void> _set(String name, String value) async => _engine?.setProperty(
    'file-local-options/$name',
    value,
    waitForInitialization: false,
  );
}
