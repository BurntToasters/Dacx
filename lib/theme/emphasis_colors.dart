import 'package:flutter/material.dart';

/// Shared opacity scale for text and fills drawn on `onSurface`.
extension EmphasisColors on ColorScheme {
  Color get textStrong => onSurface.withValues(alpha: 0.88);
  Color get textMedium => onSurface.withValues(alpha: 0.74);
  Color get textMuted => onSurface.withValues(alpha: 0.60);
  Color get textFaint => onSurface.withValues(alpha: 0.40);
  Color get hoverFill => onSurface.withValues(alpha: 0.08);
  Color get subtleFill => onSurface.withValues(alpha: 0.04);
}
