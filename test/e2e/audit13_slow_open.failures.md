# Files that open slowly: failure modes

Written before the code, per AGENTS.md. "Slow" means the length of the file is
known only more than 1 s after opening, for example on a sleeping disk.

- M11.1 The file starts from the beginning instead of the saved position.
- M11.2 A periodic save, a pause or a close during the wait overwrites the saved position.
- M11.3 Another file is opened during the wait, and the late length moves that file or changes a saved position.
- M11.4 The user seeks during the wait, and the late resume then jumps away from that place.
- M11.5 The saved position is too close to the end, and the late length does not clear it.
- M11.6 After the late resume, new positions are no longer saved.
- M11.7 Opening the same file again while it is still opening leaves it paused.
- M11.8 A file whose length stays unknown jumps back after it has already played for a while.

Run: `flutter test test/e2e/audit13_slow_open_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-slow-open-report.json`.
