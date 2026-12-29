import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Dialog width clamped to the window, keeping a 24px gutter on each side.
double dialogWidth(BuildContext context, double desired) {
  final available = MediaQuery.sizeOf(context).width - 48;
  return math.min(desired, math.max(280.0, available));
}

double dialogHeight(BuildContext context, double desired) {
  final available = MediaQuery.sizeOf(context).height - 120;
  return math.min(desired, math.max(160.0, available));
}

/// Tighter inset on a short or narrow window so the actions stay on screen.
EdgeInsets dialogInsetPadding(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  final compact = size.height < 420 || size.width < 520;
  return EdgeInsets.symmetric(
    horizontal: compact ? 16 : 40,
    vertical: compact ? 8 : 24,
  );
}

/// Lets a long path wrap instead of overflowing the dialog.
String breakLongToken(String text) {
  return text.replaceAllMapped(RegExp(r'[/\\._-]'), (m) => '${m[0]}\u200B');
}
