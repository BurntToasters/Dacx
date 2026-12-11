part of '../main.dart';

class _MacInstallLocationWarning extends StatefulWidget {
  final DebugLogService debugLog;
  final GlobalKey<NavigatorState> navigatorKey;
  final bool Function() shouldWarn;
  final Widget child;

  const _MacInstallLocationWarning({
    required this.debugLog,
    required this.navigatorKey,
    required this.shouldWarn,
    required this.child,
  });

  @override
  State<_MacInstallLocationWarning> createState() =>
      _MacInstallLocationWarningState();
}

class _MacInstallLocationWarningState
    extends State<_MacInstallLocationWarning> {
  bool _scheduled = false;
  bool _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_showIfNeeded());
    });
  }

  Future<void> _showIfNeeded() async {
    if (!mounted || _shown) return;
    if (!widget.shouldWarn()) return;
    final navigatorContext = widget.navigatorKey.currentContext;
    if (navigatorContext == null || !navigatorContext.mounted) return;
    _shown = true;
    widget.debugLog.log(
      category: DebugLogCategory.update,
      event: 'macos_install_location_warning',
      message: 'Dacx is running outside /Applications.',
      severity: DebugSeverity.warn,
    );
    final l10n = AppLocalizations.of(navigatorContext);
    await showDialog<void>(
      context: navigatorContext,
      builder: (context) => AlertDialog(
        title: Text(l10n.dialogMacInstallLocationTitle),
        content: Text(l10n.dialogMacInstallLocationMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.actionClose),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
