part of '../main.dart';

class _NoBounceScrollBehavior extends MaterialScrollBehavior {
  const _NoBounceScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const ClampingScrollPhysics();
  }
}

class _ThemeInputs {
  final Color seed;
  final bool blurEnabled;
  final double blurStrength;
  final double blurUiOpacity;
  final double popupAlpha;

  const _ThemeInputs({
    required this.seed,
    required this.blurEnabled,
    required this.blurStrength,
    required this.blurUiOpacity,
    required this.popupAlpha,
  });

  @override
  bool operator ==(Object other) =>
      other is _ThemeInputs &&
      other.seed.toARGB32() == seed.toARGB32() &&
      other.blurEnabled == blurEnabled &&
      other.blurStrength == blurStrength &&
      other.blurUiOpacity == blurUiOpacity &&
      other.popupAlpha == popupAlpha;

  @override
  int get hashCode => Object.hash(
    seed.toARGB32(),
    blurEnabled,
    blurStrength,
    blurUiOpacity,
    popupAlpha,
  );
}

class _ShellInputs {
  final ThemeMode themeMode;
  final _ThemeInputs theme;

  const _ShellInputs({required this.themeMode, required this.theme});

  @override
  bool operator ==(Object other) =>
      other is _ShellInputs &&
      other.themeMode == themeMode &&
      other.theme == theme;

  @override
  int get hashCode => Object.hash(themeMode, theme);
}

class _ThemeBundle {
  final ThemeData light;
  final ThemeData dark;

  const _ThemeBundle({required this.light, required this.dark});
}
