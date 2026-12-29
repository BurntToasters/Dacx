# Dialog focus and doubled dialogs: failure modes

Written before the code, per AGENTS.md.

- M40.1 After switching away and back with Open URL open, the player takes the keyboard: M mutes, F enters fullscreen, and Escape does not close the dialog. The text field does not get focus back. The same happens for a window focus event alone, when the app resumes before that event, and when it resumes after it.
- M40.2 After switching away and back with Settings open, M mutes and Escape does not close Settings.
- M40.3 With nothing on top, returning to the window leaves the player without the keyboard.
- M40.4 A file picker, or hidden chrome, that restores focus while a dialog is open gives the keyboard to the player behind it.
- M40.5 Pressing I twice quickly opens two Media info dialogs. After one closes, or after showing it failed, I cannot open it again.
- M40.6 Open URL used twice (shortcut, or the path the macOS File menu uses) stacks two dialogs. After one closes, or after showing it failed, Open URL cannot open again.

Run: `flutter test test/e2e/audit13_dialog_focus_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-dialog-focus-report.json`.
