# Private data in the debug log: failure modes

Written before the code, per AGENTS.md. People paste the exported log into
public issues. A path may show its file name only, and a web address may show
its server and path only. This list adds to
`test/services/debug_log_redaction.failures.md`.

Leaks:

- M23.1 A folder name after an apostrophe, a comma or a parenthesis in a path, with or without quotes around the path.
- M23.2 A path right after other characters: `[`, `<`, `{` or `error:`.
- M23.3 The user name, when the path is the home folder itself.
- M23.4 Paths written as addresses: `file://server/share`, `file:/`, `smb://`, and `~/`.
- M23.5 The name and password in an address that has a comma or a slash in the password, that is not valid, or that is not a web address (`rtsp://`).
- M23.6 Tokens after a comma, a semicolon or `;jsessionid=` in an address.
- M23.7 A second path or address after the first, on the same line or a later one.
- M23.8 Any of these in the details, or in the error file that Dacx keeps on disk.

Too much removed:

- M23.9 Text without a path changes, or the file name, the error text after a path, the server name or the lines of a stack trace are lost.

Run: `flutter test test/e2e/audit13_log_redaction_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-log-redaction-report.json`.
