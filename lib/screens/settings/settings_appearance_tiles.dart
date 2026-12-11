part of '../settings_screen.dart';

extension _SettingsAppearanceTiles on _SettingsScreenState {
  String _accentColorName(AppLocalizations l10n, AccentColor ac) {
    return switch (ac) {
      AccentColor.blueGrey => l10n.accentColorBlueGrey,
      AccentColor.blue => l10n.accentColorBlue,
      AccentColor.teal => l10n.accentColorTeal,
      AccentColor.purple => l10n.accentColorPurple,
      AccentColor.red => l10n.accentColorRed,
      AccentColor.orange => l10n.accentColorOrange,
      AccentColor.green => l10n.accentColorGreen,
      AccentColor.pink => l10n.accentColorPink,
    };
  }

  Widget _themeModeTile() {
    final l10n = AppLocalizations.of(context);
    return SettingsRow(
      title: Text(l10n.settingsTheme),
      control: SegmentedButton<ThemeMode>(
        segments: [
          ButtonSegment(
            value: ThemeMode.dark,
            label: Text(l10n.settingsThemeDark),
          ),
          ButtonSegment(
            value: ThemeMode.light,
            label: Text(l10n.settingsThemeLight),
          ),
          ButtonSegment(
            value: ThemeMode.system,
            label: Text(l10n.settingsThemeSystem),
          ),
        ],
        selected: {_s.themeMode},
        onSelectionChanged: (s) => _setState(() {
          _s.themeMode = s.first;
          _log(
            'theme_mode_changed',
            detailsBuilder: () => {'value': s.first.name},
          );
        }),
      ),
    );
  }

  Widget _accentColorTile(ColorScheme colorScheme) {
    final l10n = AppLocalizations.of(context);
    return SettingsRow(
      title: Text(l10n.settingsAccentColor),
      control: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: AccentColor.values
            .map(
              (ac) => _AccentSwatch(
                key: Key('accent-swatch-${ac.name}'),
                accent: ac,
                name: _accentColorName(l10n, ac),
                semanticsLabel: l10n.semanticsAccentColor(
                  _accentColorName(l10n, ac),
                ),
                selected: ac == _s.accentColor,
                colorScheme: colorScheme,
                onSelected: () => _setState(() {
                  _s.accentColor = ac;
                  _log(
                    'accent_color_changed',
                    detailsBuilder: () => {'value': ac.name},
                  );
                }),
              ),
            )
            .toList(),
      ),
    );
  }

  Widget _windowOpacityTile() {
    final l10n = AppLocalizations.of(context);
    final opacity = _s.windowOpacity.clamp(
      SettingsService.windowOpacityMin,
      1.0,
    );
    final percent = (opacity * 100).round();
    final windowsBlurMode =
        (Platform.isWindows || Platform.isMacOS || Platform.isLinux) &&
        _s.windowBlurEnabled;
    const minOpacity = SettingsService.windowOpacityMin;
    final divisions = ((1.0 - minOpacity) / 0.05).round();

    return ListTile(
      title: Text(l10n.settingsWindowOpacity),
      subtitle: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (windowsBlurMode) Text(l10n.settingsWindowOpacityBlurNote),
          Slider(
            value: opacity,
            min: minOpacity,
            max: 1.0,
            divisions: divisions,
            label: '$percent%',
            onChanged: (v) => _setState(() {
              _s.windowOpacity = v;
              _log(
                'window_opacity_changed',
                detailsBuilder: () => {'value': v.toStringAsFixed(3)},
              );
            }),
          ),
        ],
      ),
      trailing: Text(l10n.settingsPercent(percent)),
    );
  }

  Widget _windowBlurTile() {
    final l10n = AppLocalizations.of(context);
    final isSupported =
        Platform.isWindows ||
        Platform.isMacOS ||
        (Platform.isLinux &&
            _s.experimentalFeaturesEnabled &&
            _s.linuxCompositorBlurExperimental);
    final effectiveEnabled = isSupported && _s.windowBlurEnabled;

    return SwitchListTile(
      title: Text(l10n.settingsBackgroundBlur),
      subtitle: Text(
        Platform.isLinux
            ? (_s.linuxCompositorBlurExperimental
                  ? l10n.settingsBlurLinuxExperimentalOn
                  : l10n.settingsBlurLinuxExperimentalOff)
            : l10n.settingsBlurNativeSubtitle,
      ),
      value: effectiveEnabled,
      onChanged: isSupported
          ? (v) => _setState(() {
              _s.windowBlurEnabled = v;
              _log('window_blur_changed', detailsBuilder: () => {'value': v});
            })
          : null,
    );
  }

  Widget _windowBlurStrengthTile() {
    final l10n = AppLocalizations.of(context);
    final isSupported =
        Platform.isWindows ||
        Platform.isMacOS ||
        (Platform.isLinux &&
            _s.experimentalFeaturesEnabled &&
            _s.linuxCompositorBlurExperimental);
    final strength = _s.windowBlurStrength;
    final percent = (strength * 100).round();

    return ListTile(
      title: Text(l10n.settingsGlassStrength),
      subtitle: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            Platform.isWindows
                ? l10n.settingsBlurIntensityWindows
                : Platform.isLinux
                ? l10n.settingsBlurIntensityLinux
                : l10n.settingsBlurIntensityMac,
          ),
          Slider(
            value: strength,
            min: 0.0,
            max: 1.0,
            divisions: 10,
            label: '$percent%',
            onChanged: isSupported && _s.windowBlurEnabled
                ? (v) => _setState(() {
                    _s.windowBlurStrength = v;
                    _log(
                      'window_blur_strength_changed',
                      detailsBuilder: () => {'value': v.toStringAsFixed(3)},
                    );
                  })
                : null,
          ),
        ],
      ),
      trailing: Text(l10n.settingsPercent(percent)),
    );
  }
}
