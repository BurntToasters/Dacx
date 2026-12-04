import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

/// Centred spinner shown once a stream has buffered continuously for [delay].
class BufferingIndicator extends StatefulWidget {
  const BufferingIndicator({
    super.key,
    required this.buffering,
    this.delay = const Duration(milliseconds: 400),
  });

  final bool buffering;
  final Duration delay;

  @override
  State<BufferingIndicator> createState() => _BufferingIndicatorState();
}

class _BufferingIndicatorState extends State<BufferingIndicator> {
  Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    if (widget.buffering) _arm();
  }

  @override
  void didUpdateWidget(BufferingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.buffering == oldWidget.buffering) return;
    if (widget.buffering) {
      _arm();
      return;
    }
    _timer?.cancel();
    _timer = null;
    if (_visible) setState(() => _visible = false);
  }

  void _arm() {
    _timer?.cancel();
    _timer = Timer(widget.delay, () {
      _timer = null;
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return IgnorePointer(
      child: Semantics(
        label: AppLocalizations.of(context).semanticsBuffering,
        child: const Center(child: CircularProgressIndicator()),
      ),
    );
  }
}
