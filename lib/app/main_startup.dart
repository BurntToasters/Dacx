part of '../main.dart';

void _installKeyboardStateRecovery() {
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    final text = details.exceptionAsString();
    if (text.contains(
          'A KeyDownEvent is dispatched, but the state shows that the physical key is already pressed',
        ) ||
        text.contains(
          'A KeyUpEvent is dispatched, but the state shows that the physical key is not pressed',
        )) {
      unawaited(HardwareKeyboard.instance.syncKeyboardState());
    }
    previousOnError?.call(details);
  };
}

/// Records build, layout, and paint errors in the debug log (and its on-disk
/// error store). Chains to the existing handler so keyboard recovery and
/// console output keep running.
void _installFrameworkErrorLogging(DebugLogService debugLog) {
  final previousOnError = FlutterError.onError;
  var reporting = false;
  FlutterError.onError = (FlutterErrorDetails details) {
    if (!reporting) {
      reporting = true;
      try {
        debugLog.log(
          category: DebugLogCategory.error,
          event: 'uncaught_flutter_error',
          message: details.exceptionAsString(),
          details: {
            if (details.library != null) 'library': details.library,
            if (details.context != null) 'context': details.context.toString(),
            if (details.stack != null) 'stack': _topFrames(details.stack!),
          },
          severity: DebugSeverity.error,
        );
      } catch (_) {
        // A failure while logging must not recurse into this handler.
      } finally {
        reporting = false;
      }
    }
    previousOnError?.call(details);
  };
}

/// First stack frames, joined on one line. Enough to locate a crash without
/// filling the persistent error log; redaction still applies on export.
String _topFrames(StackTrace stack, {int count = 12}) {
  return stack
      .toString()
      .split('\n')
      .where((line) => line.trim().isNotEmpty)
      .take(count)
      .map((line) => line.trim())
      .join(' <- ');
}

void _installAsyncErrorHandler(DebugLogService debugLog) {
  PlatformDispatcher.instance.onError = (error, stack) {
    debugLog.log(
      category: DebugLogCategory.error,
      event: 'uncaught_async_error',
      message: error.toString(),
      details: {'stack': _topFrames(stack)},
      severity: DebugSeverity.error,
    );
    // Let the platform fallback path still report the failure in production
    // even when debug logging is disabled.
    return false;
  };
}

bool _ensurePlaybackRuntime() {
  final packagedLibmpv = NativeRuntimeProbe.resolvePackagedLibmpvPath();
  if (Platform.isLinux && packagedLibmpv == null) {
    debugPrint('Dacx: libmpv not found; showing missing-runtime screen.');
    return false;
  }
  try {
    MediaKit.ensureInitialized(libmpv: packagedLibmpv);
    return true;
  } catch (e, st) {
    debugPrint('Dacx: MediaKit.ensureInitialized failed: $e\n$st');
    return false;
  }
}

bool _isPositionOnScreen(Offset pos, Size windowSize) {
  // The Flutter 3.44 Display API exposes each display's size but not its
  // origin, so an exact multi-monitor bounds check is impossible here. Use the
  // summed logical extent of all connected displays as a generous upper bound.
  // Empty display list (info not yet available) means "don't reset" so we never
  // regress a valid position. This catches the common failure mode: a position
  // saved on a monitor that has since been disconnected, leaving the window
  // far beyond the remaining desktop extent.
  final displays = PlatformDispatcher.instance.displays;
  if (displays.isEmpty) return true;
  var totalW = 0.0;
  var totalH = 0.0;
  for (final d in displays) {
    final dpr = d.devicePixelRatio <= 0 ? 1.0 : d.devicePixelRatio;
    totalW += d.size.width / dpr;
    totalH += d.size.height / dpr;
  }
  if (totalW <= 0 || totalH <= 0) return true;
  const margin = 80.0;
  final left = pos.dx;
  final top = pos.dy;
  final right = pos.dx + windowSize.width;
  final bottom = pos.dy + windowSize.height;
  final withinX = right > (-totalW + margin) && left < (totalW - margin);
  final withinY = bottom > (-totalH + margin) && top < (totalH - margin);
  return withinX && withinY;
}
