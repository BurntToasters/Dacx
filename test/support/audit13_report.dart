import 'audit9_report.dart';

/// Writes `test-results/e2e/<os>/audit13-<area>-report.json` with schema
/// `dacx.e2e.audit13.v1`. Everything else (fields, status, pass tracking) is
/// inherited from [Audit9Report].
class Audit13Report extends Audit9Report {
  Audit13Report(super.area, {required super.expectedIds, super.reportDir});

  static const schema = 'dacx.e2e.audit13.v1';

  @override
  String get filePrefix => 'audit13';

  @override
  String get schemaId => schema;
}
