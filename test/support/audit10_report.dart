import 'audit9_report.dart';

/// Writes `test-results/e2e/<os>/audit10-<area>-report.json` with schema
/// `dacx.e2e.audit10.v1`. Everything else (fields, status, pass tracking) is
/// inherited from [Audit9Report].
class Audit10Report extends Audit9Report {
  Audit10Report(super.area, {required super.expectedIds, super.reportDir});

  static const schema = 'dacx.e2e.audit10.v1';

  @override
  String get filePrefix => 'audit10';

  @override
  String get schemaId => schema;
}
