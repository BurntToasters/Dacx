import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../models/chapter_info.dart';
import '../playback/player_controller.dart';
import '../services/seek_preview_service.dart';
import '../theme/emphasis_colors.dart';

const int _maxChapterTicks = 200;
const double _chapterLabelWidth = 240;
const double _chapterLabelHeight = 26;

class SeekMarker {
  const SeekMarker({required this.position, required this.label});

  final Duration position;
  final String label;
}

class SeekDurationLabel extends StatelessWidget {
  const SeekDurationLabel({
    super.key,
    required this.position,
    required this.duration,
    required this.showRemaining,
    required this.onToggle,
    this.style,
  });

  final Duration position;
  final Duration duration;
  final bool showRemaining;
  final VoidCallback onToggle;
  final TextStyle? style;

  static String format(Duration position, Duration duration, bool remaining) {
    if (!remaining || duration <= Duration.zero) {
      return PlayerController.formatDuration(duration);
    }
    final left = duration - position;
    final clamped = left.isNegative ? Duration.zero : left;
    return '-${PlayerController.formatDuration(clamped)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final message = showRemaining
        ? l10n.seekDurationToggleShowTotal
        : l10n.seekDurationToggleShowRemaining;
    return Semantics(
      button: true,
      focusable: true,
      label: message,
      value: format(position, duration, showRemaining),
      excludeSemantics: true,
      onTap: onToggle,
      child: Tooltip(
        message: message,
        excludeFromSemantics: true,
        child: InkWell(
          onTap: onToggle,
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text(
              format(position, duration, showRemaining),
              style: style,
            ),
          ),
        ),
      ),
    );
  }
}

/// A [Slider] for seeking. Flutter reports no end when a slider is removed
/// during a drag, so this calls [onSeekCancel] instead.
class SeekDragSlider extends StatefulWidget {
  const SeekDragSlider({
    super.key,
    required this.value,
    required this.max,
    required this.onSeekStart,
    required this.onSeekChange,
    required this.onSeekEnd,
    this.onSeekCancel,
    this.livePosition,
    this.enabled = true,
    this.sliderKey,
  });

  final double value;
  final double max;
  final VoidCallback onSeekStart;
  final ValueChanged<double> onSeekChange;
  final ValueChanged<double> onSeekEnd;
  final VoidCallback? onSeekCancel;

  /// Moves the slider between builds of the parent. Used instead of [value].
  final ValueListenable<Duration>? livePosition;
  final bool enabled;
  final Key? sliderKey;

  @override
  State<SeekDragSlider> createState() => _SeekDragSliderState();
}

class _SeekDragSliderState extends State<SeekDragSlider> {
  bool _dragging = false;

  @override
  void dispose() {
    if (_dragging) widget.onSeekCancel?.call();
    super.dispose();
  }

  void _start(double _) {
    _dragging = true;
    widget.onSeekStart();
  }

  void _end(double value) {
    _dragging = false;
    widget.onSeekEnd(value);
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.livePosition;
    if (live == null || !widget.enabled) return _slider(widget.value);
    return RepaintBoundary(
      child: ValueListenableBuilder(
        valueListenable: live,
        builder: (_, position, _) =>
            _slider(position.inMilliseconds.toDouble().clamp(0.0, widget.max)),
      ),
    );
  }

  Widget _slider(double value) {
    return Slider(
      key: widget.sliderKey,
      value: value,
      max: widget.max,
      onChangeStart: widget.enabled ? _start : null,
      onChanged: widget.enabled ? widget.onSeekChange : null,
      onChangeEnd: widget.enabled ? _end : null,
    );
  }
}

class SeekSliderWithHover extends StatefulWidget {
  const SeekSliderWithHover({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeekStart,
    required this.onSeekChange,
    required this.onSeekEnd,
    this.onSeekCancel,
    this.livePosition,
    this.previewService,
    this.previewEnabled = false,
    this.markerPositions = const [],
    this.rangeStart,
    this.rangeEnd,
    this.chapters = const [],
  });

  final Duration position;
  final Duration duration;
  final VoidCallback onSeekStart;
  final ValueChanged<double> onSeekChange;
  final ValueChanged<double> onSeekEnd;
  final VoidCallback? onSeekCancel;

  /// See [SeekDragSlider.livePosition].
  final ValueListenable<Duration>? livePosition;
  final SeekPreviewService? previewService;
  final bool previewEnabled;
  final List<SeekMarker> markerPositions;
  final Duration? rangeStart;
  final Duration? rangeEnd;
  final List<ChapterInfo> chapters;

  @override
  State<SeekSliderWithHover> createState() => _SeekSliderWithHoverState();
}

class _SeekSliderWithHoverState extends State<SeekSliderWithHover> {
  double? _hoverFraction;
  Uint8List? _previewBytes;
  int _previewRequestId = 0;

  static const double _previewWidth = 200;
  static const double _previewHeight = 112;

  /// [Slider] insets its track by the radius of its press overlay. Everything
  /// drawn over the bar uses the same inset, so it matches where a click lands.
  static const double _trackInset = 24;

  static double _trackWidth(double width) =>
      math.max(0.0, width - 2 * _trackInset);

  static double _xAt(double fraction, double width) =>
      _trackInset + _trackWidth(width) * fraction.clamp(0.0, 1.0);

  static double _fractionAt(double x, double width) {
    final track = _trackWidth(width);
    return track == 0 ? 0 : ((x - _trackInset) / track).clamp(0.0, 1.0);
  }

  /// Chapters strictly inside the bar that start after the beginning.
  List<ChapterInfo> _chapterTicks(double maxMs) {
    if (maxMs <= 0) return const [];
    return widget.chapters
        .where((c) => c.time > Duration.zero && c.time.inMilliseconds < maxMs)
        .take(_maxChapterTicks)
        .toList(growable: false);
  }

  /// Title of the last chapter at or before [time], or null if none has one.
  String? _chapterTitleAt(Duration time) {
    ChapterInfo? found;
    for (final chapter in widget.chapters) {
      if (chapter.time > time || chapter.time >= widget.duration) continue;
      if (found == null || chapter.time >= found.time) found = chapter;
    }
    final title = found?.title.trim();
    return title == null || title.isEmpty ? null : title;
  }

  Widget _buildHoverLabel(double maxWidth, double maxMs, bool showPreview) {
    final fraction = _hoverFraction!;
    final hoverTime = Duration(milliseconds: (maxMs * fraction).toInt());
    final title = _chapterTitleAt(hoverTime);
    final bubbleWidth = showPreview
        ? _previewWidth
        : (title != null ? _chapterLabelWidth : 56.0);
    final left = (_xAt(fraction, maxWidth) - bubbleWidth / 2)
        .clamp(0.0, math.max(0.0, maxWidth - bubbleWidth))
        .toDouble();
    final top =
        (showPreview ? -(_previewHeight + 34) : -28.0) -
        (title != null ? _chapterLabelHeight : 0);
    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: SizedBox(
          width: title != null ? bubbleWidth : null,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (showPreview)
                Container(
                  width: _previewWidth,
                  height: _previewHeight,
                  margin: const EdgeInsets.only(bottom: 4),
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.18),
                      width: 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.45),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Image.memory(
                    _previewBytes!,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    width: _previewWidth,
                    height: _previewHeight,
                  ),
                ),
              if (title != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.74),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    title,
                    key: const ValueKey('seek-hover-chapter'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.74),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  PlayerController.formatDuration(hoverTime),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _maybeRequestPreview(double fraction, double maxMs) {
    final svc = widget.previewService;
    if (!widget.previewEnabled || svc == null || maxMs <= 0) return;
    final target = Duration(milliseconds: (maxMs * fraction).toInt());
    final id = ++_previewRequestId;
    svc.requestPreview(target).then((bytes) {
      if (!mounted || id != _previewRequestId) return;
      if (bytes == null) return;
      setState(() => _previewBytes = bytes);
    });
  }

  @override
  Widget build(BuildContext context) {
    final maxMs = widget.duration.inMilliseconds.toDouble();
    final showPreview = widget.previewEnabled && _previewBytes != null;
    final positionLabel = PlayerController.formatDuration(widget.position);
    final durationLabel = PlayerController.formatDuration(widget.duration);
    final ticks = _chapterTicks(maxMs);
    return MergeSemantics(
      child: Semantics(
        slider: true,
        label: AppLocalizations.of(context).semanticsSeekBar,
        value: AppLocalizations.of(context)
            .semanticsSeekBarValue(positionLabel, durationLabel),
        child: LayoutBuilder(
          builder: (context, constraints) {
            return Stack(
              clipBehavior: Clip.none,
              children: [
                if (maxMs > 0 &&
                    widget.rangeStart != null &&
                    widget.rangeEnd != null &&
                    widget.rangeEnd! >= widget.rangeStart!)
                  Positioned(
                    left: _xAt(
                      widget.rangeStart!.inMilliseconds / maxMs,
                      constraints.maxWidth,
                    ),
                    right:
                        constraints.maxWidth -
                        _xAt(
                          widget.rangeEnd!.inMilliseconds / maxMs,
                          constraints.maxWidth,
                        ),
                    top: 19,
                    child: IgnorePointer(
                      child: Semantics(
                        container: true,
                        label: AppLocalizations.of(context)
                            .seekLoopRangeSemantics(
                              PlayerController.formatDuration(
                                widget.rangeStart!,
                              ),
                              PlayerController.formatDuration(widget.rangeEnd!),
                            ),
                        child: Container(
                          height: 4,
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary
                                .withValues(alpha: 0.44),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (maxMs > 0)
                  for (final marker in widget.markerPositions)
                    Positioned(
                      left:
                          _xAt(
                            marker.position.inMilliseconds / maxMs,
                            constraints.maxWidth,
                          ) -
                          3,
                      top: 15,
                      child: IgnorePointer(
                        child: Semantics(
                          container: true,
                          label: AppLocalizations.of(context)
                              .seekMarkerSemantics(marker.label),
                          child: Container(
                            width: 6,
                            height: 12,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.secondary,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ),
                    ),
                for (var i = 0; i < ticks.length; i++)
                  Positioned(
                    left:
                        _xAt(
                          ticks[i].time.inMilliseconds / maxMs,
                          constraints.maxWidth,
                        ) -
                        1,
                    top: 15,
                    child: IgnorePointer(
                      child: Container(
                        key: ValueKey('seek-chapter-tick-$i'),
                        width: 2,
                        height: 12,
                        color: Theme.of(context).colorScheme.textMuted,
                      ),
                    ),
                  ),
                MouseRegion(
                  onHover: (e) {
                    final fraction = _fractionAt(
                      e.localPosition.dx,
                      constraints.maxWidth,
                    );
                    setState(() {
                      _hoverFraction = fraction;
                    });
                    _maybeRequestPreview(fraction, maxMs);
                  },
                  onExit: (_) {
                    _previewRequestId++;
                    setState(() {
                      _hoverFraction = null;
                      _previewBytes = null;
                    });
                  },
                  child: SeekDragSlider(
                    value: widget.position.inMilliseconds.toDouble().clamp(
                      0.0,
                      maxMs,
                    ),
                    max: maxMs,
                    onSeekStart: widget.onSeekStart,
                    onSeekChange: widget.onSeekChange,
                    onSeekEnd: widget.onSeekEnd,
                    onSeekCancel: widget.onSeekCancel,
                    livePosition: widget.livePosition,
                  ),
                ),
                if (_hoverFraction != null && maxMs > 0)
                  _buildHoverLabel(constraints.maxWidth, maxMs, showPreview),
              ],
            );
          },
        ),
      ),
    );
  }
}
