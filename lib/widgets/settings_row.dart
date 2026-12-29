import 'package:flutter/material.dart';

class SettingsRow extends StatelessWidget {
  static const double _stackBelowWidth = 560.0;

  final Widget title;
  final Widget? subtitle;
  final Widget control;

  const SettingsRow({
    super.key,
    required this.title,
    required this.control,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final texts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        DefaultTextStyle.merge(
          style: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurface,
          ),
          child: title,
        ),
        if (subtitle != null)
          DefaultTextStyle.merge(
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            child: subtitle!,
          ),
      ],
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(1);
            final stacked =
                constraints.maxWidth + 32 < _stackBelowWidth ||
                (scale > 1 &&
                    constraints.maxWidth + 32 < _stackBelowWidth * scale);
            final controlMaxWidth = constraints.maxWidth > 16
                ? constraints.maxWidth - 16
                : 0.0;
            Widget scaledControl(Alignment alignment) {
              return FittedBox(
                fit: BoxFit.scaleDown,
                alignment: alignment,
                child: control,
              );
            }

            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  texts,
                  const SizedBox(height: 8),
                  SizedBox(
                    width: constraints.maxWidth,
                    child: scaledControl(Alignment.centerLeft),
                  ),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: texts),
                const SizedBox(width: 16),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: controlMaxWidth),
                  child: scaledControl(Alignment.centerRight),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
