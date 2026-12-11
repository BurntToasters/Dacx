import 'audit9_report.dart';

/// Beta.2 report for the seek-preview/media-session audit fixes.
///
/// Keeps the existing audit9 JSON shape so dashboards can consume it, and adds
/// the candidate version and an explicit scenario-complete flag.
final class Beta2AuditPreviewMediaReport extends Audit9Report {
  Beta2AuditPreviewMediaReport(super.area, {required super.expectedIds});

  static const schemaIdValue = 'dacx.e2e.beta2.preview-media.v1';
  static const candidateVersion = '1.1.0-beta.2';

  @override
  String get filePrefix => 'beta2';

  @override
  String get schemaId => schemaIdValue;

  @override
  Map<String, Object?> toJson() {
    final json = super.toJson();
    final missing = json['missing'] as List<Object?>;
    return {
      ...json,
      'version': candidateVersion,
      'scenario_complete': missing.isEmpty,
    };
  }
}
