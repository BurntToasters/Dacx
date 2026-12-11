import 'audit9_report.dart';

/// Writes `test-results/e2e/<os>/audit12-<area>-report.json` with schema
/// `dacx.e2e.audit12.v1`. Everything else (fields, status, pass tracking) is
/// inherited from [Audit9Report].
class Audit12Report extends Audit9Report {
  Audit12Report(super.area, {required super.expectedIds, super.reportDir});

  static const schema = 'dacx.e2e.audit12.v1';

  @override
  String get filePrefix => 'audit12';

  @override
  String get schemaId => schema;
}
