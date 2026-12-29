# Windows Jump List: failure modes

Written before the code, per AGENTS.md. Windows keeps the list in a file under
`%APPDATA%\Microsoft\Windows\Recent\CustomDestinations`, so the test can read
what the taskbar would show.

- M20.1 "Clear recent files" leaves the file names in the Jump List.
- M20.2 An entry has no title, so Windows shows a wrong name or leaves it out.
- M20.3 After a clear, new files no longer appear.
- M20.4 A name with letters outside ASCII is damaged.

Run on Windows: `flutter test -d windows integration_test/windows_jump_list_e2e_test.dart`.
Report: `test-results/e2e/windows/audit13-jump-list-report.json`.
