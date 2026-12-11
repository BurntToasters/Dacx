part of '../settings_screen.dart';

extension _SettingsExperimentalTiles on _SettingsScreenState {
  Widget _linuxCompositorBlurTile() {
    final l10n = AppLocalizations.of(context);
    if (!_s.experimentalFeaturesEnabled) {
      return const SizedBox.shrink();
    }
    return SwitchListTile(
      secondary: _experimentalWarningIcon(),
      title: Text(l10n.settingsLinuxCompositorBlur),
      subtitle: Text(l10n.settingsLinuxCompositorBlurSubtitle),
      value: _s.linuxCompositorBlurExperimental,
      onChanged: (v) => _setState(() {
        _s.linuxCompositorBlurExperimental = v;
        _log(
          'linux_compositor_blur_changed',
          detailsBuilder: () => {'value': v},
        );
      }),
    );
  }

  /// Kept for when [PlaybackMixPolicy.userFacingEnabled] is restored.
  Widget _multiAudioMixTile() {
    final l10n = AppLocalizations.of(context);
    return SwitchListTile(
      secondary: _experimentalWarningIcon(),
      title: Text(l10n.menuMixAllAudioTracks),
      subtitle: Text(l10n.settingsMultiAudioMixSubtitle),
      value: _s.multiAudioMix,
      onChanged: (v) => _setState(() {
        _s.multiAudioMix = v;
        _log('multi_audio_mix_changed', detailsBuilder: () => {'value': v});
      }),
    );
  }

  Widget _experimentalFeaturesTile() {
    final l10n = AppLocalizations.of(context);
    return SwitchListTile(
      secondary: _experimentalWarningIcon(),
      title: Text(l10n.settingsExperimentalEnable),
      subtitle: Text(
        '${l10n.settingsExperimentalUnstable}\n${l10n.settingsExperimentalStoredPrefsHint}',
      ),
      isThreeLine: true,
      value: _s.experimentalFeaturesEnabled,
      onChanged: (v) {
        _setState(() {
          _s.experimentalFeaturesEnabled = v;
          _log(
            'experimental_features_changed',
            detailsBuilder: () => {'value': v},
          );
        });
      },
    );
  }

  ({Color background, Color border, Color icon}) _experimentalColors(
    BuildContext context,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final amber = Color.lerp(scheme.tertiary, Colors.amber, 0.72)!;
    final background = Color.alphaBlend(
      amber.withValues(alpha: isDark ? 0.16 : 0.11),
      scheme.surface,
    );
    final border = amber.withValues(alpha: isDark ? 0.45 : 0.36);
    final icon = Color.lerp(
      amber,
      isDark ? Colors.amber.shade200 : Colors.amber.shade700,
      0.22,
    )!;
    return (background: background, border: border, icon: icon);
  }

  Widget _experimentalWarningIcon() {
    final colors = _experimentalColors(context);
    return Icon(Icons.warning_amber_rounded, color: colors.icon);
  }

  Widget _experimentalTile(Widget child) {
    final colors = _experimentalColors(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.border),
        ),
        child: Material(
          color: colors.background,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}
