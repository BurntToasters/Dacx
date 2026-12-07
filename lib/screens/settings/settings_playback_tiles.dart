part of '../settings_screen.dart';

extension _SettingsPlaybackTiles on _SettingsScreenState {
  Widget _speedTile() {
    final l10n = AppLocalizations.of(context);
    return SettingsRow(
      title: Text(l10n.settingsPlaybackSpeed),
      control: DropdownButton<double>(
        value: PlaybackSpeedPolicy.nearestPreset(_s.speed),
        underline: const SizedBox.shrink(),
        items: [
          for (final rate in PlaybackSpeedPolicy.presets)
            DropdownMenuItem(
              value: rate,
              child: Text(PlaybackSpeedPolicy.formatLabel(rate)),
            ),
        ],
        onChanged: (v) {
          if (v != null) {
            _setState(() => _s.speed = v);
            _log(
              'playback_speed_changed',
              detailsBuilder: () => {'value': v.toStringAsFixed(2)},
            );
          }
        },
      ),
    );
  }

  String _loopModeLabel(AppLocalizations l10n, LoopMode mode) {
    return switch (mode) {
      LoopMode.none => l10n.settingsLoopOff,
      LoopMode.single => l10n.settingsLoopSingle,
      LoopMode.loop => l10n.settingsLoopAll,
    };
  }

  Widget _loopModeTile() {
    final l10n = AppLocalizations.of(context);
    return SettingsRow(
      title: Text(l10n.settingsLoopMode),
      control: SegmentedButton<LoopMode>(
        segments: LoopMode.values
            .map(
              (m) =>
                  ButtonSegment(value: m, label: Text(_loopModeLabel(l10n, m))),
            )
            .toList(),
        selected: {_s.loopMode},
        onSelectionChanged: (s) => _setState(() {
          _s.loopMode = s.first;
          _log(
            'loop_mode_changed',
            detailsBuilder: () => {'value': s.first.name},
          );
        }),
      ),
    );
  }

  Widget _screenshotFormatTile() {
    final l10n = AppLocalizations.of(context);
    return SettingsRow(
      title: Text(l10n.settingsScreenshotFormat),
      control: SegmentedButton<String>(
        segments: [
          ButtonSegment(
            value: 'png',
            label: Text(l10n.settingsScreenshotFormatPng),
          ),
          ButtonSegment(
            value: 'jpg',
            label: Text(l10n.settingsScreenshotFormatJpg),
          ),
        ],
        selected: {_s.screenshotFormat},
        onSelectionChanged: (s) => _setState(() {
          _s.screenshotFormat = s.first;
          _log(
            'screenshot_format_changed',
            detailsBuilder: () => {'value': s.first},
          );
        }),
      ),
    );
  }

  Widget _hwDecTile() {
    final l10n = AppLocalizations.of(context);
    final hwAccelEnabled =
        HardwareAccelerationService.shouldEnableHardwareAcceleration(_s.hwDec);
    final hwReason = HardwareAccelerationService.debugStatusReason(_s.hwDec);

    return SettingsRow(
      title: Text(l10n.settingsHardwareAcceleration),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.settingsHardwareAccelerationRestartNote),
          if (_s.debugModeEnabled) ...[
            const SizedBox(height: 4),
            Text(
              l10n.settingsHwAccelDebugActive(
                hwAccelEnabled ? l10n.hwAccelStateYes : l10n.hwAccelStateNo,
              ),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              l10n.settingsHwAccelDebugReason(hwReason),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
      control: DropdownButton<String>(
        value: _s.hwDec,
        underline: const SizedBox.shrink(),
        items: [
          DropdownMenuItem(value: 'auto', child: Text(l10n.settingsHwDecAuto)),
          DropdownMenuItem(
            value: 'auto-safe',
            child: Text(l10n.settingsHwDecSafe),
          ),
          DropdownMenuItem(value: 'no', child: Text(l10n.settingsHwDecOff)),
        ],
        onChanged: (v) {
          if (v != null) {
            _setState(() => _s.hwDec = v);
            _log(
              'hardware_acceleration_mode_changed',
              category: DebugLogCategory.hwaccel,
              detailsBuilder: () => {
                'value': v,
                'active':
                    HardwareAccelerationService.shouldEnableHardwareAcceleration(
                      v,
                    ),
                'reason': HardwareAccelerationService.debugStatusReason(v),
              },
            );
          }
        },
      ),
    );
  }
}
