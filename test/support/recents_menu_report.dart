import 'audit9_report.dart';

/// Writes `test-results/e2e/<os>/recents-menu-report.json` with schema
/// `dacx.e2e.recents-menu.v1`. Everything else is inherited from
/// [Audit9Report].
class RecentsMenuReport extends Audit9Report {
  RecentsMenuReport({required super.expectedIds}) : super('menu');

  static const schema = 'dacx.e2e.recents-menu.v1';

  @override
  String get filePrefix => 'recents';

  @override
  String get schemaId => schema;
}
