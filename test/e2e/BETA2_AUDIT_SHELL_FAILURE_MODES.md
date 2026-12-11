# Beta.2 shell regression failure modes

Write regression cases before production changes.

- A saved window on a disconnected left-hand display passes a symmetric bounds check.
- A valid negative-origin display is mistaken for a disconnected monitor.
- A window with its title bar outside every real work area cannot be recovered.
- Missing, invalid, failed, or slow monitor enumeration blocks startup or invents bounds.
- Native close is not prevented while asynchronous state writes are pending.
- Repeated close requests run exit hooks or destroy the window more than once.
- A failed exit hook prevents the window from closing.

Run `flutter test --reporter=expanded test/e2e/beta2_audit_shell_e2e_test.dart`
in the isolated runner. The suite writes an Audit9-format report with all case IDs.
Native OS close delivery still requires package-level validation.
