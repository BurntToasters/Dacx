part of '../settings_screen.dart';

class _AccentSwatch extends StatefulWidget {
  final AccentColor accent;
  final String name;
  final String semanticsLabel;
  final bool selected;
  final ColorScheme colorScheme;
  final VoidCallback onSelected;

  const _AccentSwatch({
    super.key,
    required this.accent,
    required this.name,
    required this.semanticsLabel,
    required this.selected,
    required this.colorScheme,
    required this.onSelected,
  });

  @override
  State<_AccentSwatch> createState() => _AccentSwatchState();
}

class _AccentSwatchState extends State<_AccentSwatch> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final onSurface = widget.colorScheme.onSurface;
    return Tooltip(
      message: widget.name,
      child: Semantics(
        label: widget.semanticsLabel,
        button: true,
        selected: widget.selected,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: (value) => setState(() => _focused = value),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onSelected();
                return null;
              },
            ),
          },
          child: GestureDetector(
            onTap: widget.onSelected,
            child: DecoratedBox(
              key: _focused
                  ? Key('accent-swatch-ring-${widget.accent.name}')
                  : null,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: _focused
                    ? Border.all(color: onSurface, width: 2)
                    : null,
              ),
              child: SizedBox(
                width: 36,
                height: 36,
                child: Center(
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: widget.accent.color,
                      shape: BoxShape.circle,
                      border: widget.selected
                          ? Border.all(color: onSurface, width: 2.5)
                          : null,
                    ),
                    child: widget.selected
                        ? Icon(Icons.check, size: 16, color: onSurface)
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OffsetCircleBorder extends CircleBorder {
  final double offset;
  const _OffsetCircleBorder(this.offset, {super.side});

  Rect _shift(Rect rect) {
    return Rect.fromLTWH(
      rect.left + offset,
      rect.top,
      rect.height,
      rect.height,
    );
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) {
    return super.getInnerPath(_shift(rect), textDirection: textDirection);
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    return super.getOuterPath(_shift(rect), textDirection: textDirection);
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    super.paint(canvas, _shift(rect), textDirection: textDirection);
  }

  @override
  _OffsetCircleBorder copyWith({BorderSide? side, double? eccentricity}) {
    return _OffsetCircleBorder(offset, side: side ?? this.side);
  }
}
