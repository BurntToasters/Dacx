# Installer files after a Windows update: failure modes

Written before the code, per AGENTS.md. An update downloads its installer
(about 65 MB) into `updates/attempt-*` and hands it to the update helper. The
handoff marker protects that folder for good, so nothing ever removed it.

Dacx now removes a marked folder at start when the version that runs is the
version of that update or a later one. Then the installer has done its work.

- M22.1 After an update, the installer stays on the disk.
- M22.2 Installers that earlier versions left behind stay on the disk.
- M22.3 The installer of an update that is not installed yet is removed while the helper needs it.
- M22.4 A folder is removed although its marker, its version or the running version cannot be read.
- M22.5 Files are removed while another Dacx prepares an update.
- M22.6 The helper still runs from the folder: the installer must go now and the rest at a later start.
- M22.7 A start without leftovers creates files, or blocks an update that the user starts right away.
- M22.8 The message about the finished update no longer appears.

Known limit: after a cancelled or failed update, its installer stays until a
later update succeeds.

Run: `flutter test test/e2e/audit13_update_leftovers_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-update-leftovers-report.json`.
