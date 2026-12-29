# Resetting one shortcut: failure modes

Written before the code, per AGENTS.md. "Reset to default" gave the default key
back without looking who uses it now. Two actions then had the same key and one
of them silently did nothing.

- M27.1 Resetting an action whose default key is used by another action asks nothing.
- M27.2 After confirming, the key still belongs to both actions, or the other action loses its other keys.
- M27.3 After cancelling, something changed.
- M27.4 Resetting without a conflict asks a question or does nothing.
