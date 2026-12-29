# Saved positions with two windows: failure modes

Written before the code, per AGENTS.md. Each window keeps the saved positions in
memory and wrote its own view of the oldest entries back.

- M29.1 A file resumes from where this window last knew it, not from where the other window left it.
- M29.2 With 100 saved files, saving one more in this window removes a position that the other window just saved.
- M29.3 The list grows past 100 files.
- M29.4 A position saved in this window, but not written yet, is lost when the file is read again.
- M29.5 A position removed in this window comes back.
- M29.6 If the file cannot be read for a moment, this window forgets what it knew.
