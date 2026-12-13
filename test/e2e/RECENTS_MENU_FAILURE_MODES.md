# Recents menu E2E failure inventory

Recent files live in one place in the window: the history menu in the dock. The
welcome card does not list them. Written before the change.

Each id maps to a test in `test/e2e/recents_menu_e2e_test.dart`, which writes
`test-results/e2e/<os>/recents-menu-report.json` with schema
`dacx.e2e.recents-menu.v1`. Menu placement, item icons, titles, the ten-item
limit and long names stay covered by `AUDIT11_FAILURE_MODES.md` (M2.x, M5.x).

## R1 Welcome card (real `PlayerScreen`)

- R1.1 With recent files stored, the card shows a recent file name, a "Recent" heading or a Reopen Last button.
- R1.2 The card has a different size, or a smaller hero icon, with recent files than without.

## R2 History menu (dock)

- R2.1 The dock still has a separate Reopen Last button or a caret next to the history button.
- R2.2 With no recent files the button is enabled, opens an empty menu, or disappears and moves its neighbours.
- R2.3 The menu is not in this order: Reopen last file, recent files newest first, Clear recent files.
- R2.4 Reopen last file does not show its active shortcut, or shows an empty hint when it is unbound.
- R2.5 A menu item fires no callback, fires twice, or fires another item's callback.
- R2.6 Two files with the same name cannot be told apart, because a row has no full-path tooltip.
- R2.7 The narrow-window menu has no Clear recent files, or shows it when there is nothing to clear.
- R2.8 The menu overflows at text scale 2.0 or in a 300 px tall window.
- R2.9 The history icon is a different colour from the buttons beside it. Found in a render during the change.

## R3 Wiring (real `PlayerScreen`)

- R3.1 Reopen last file in the menu does not open the newest recent file.
- R3.2 Clear recent files leaves entries in settings, or the button stays enabled.
- R3.3 Clear recent files from the dock or from the macOS File menu leaves `errors.log`, which holds file paths, on disk.
- R3.4 Keyboard shortcuts stop working after the menu is dismissed, or after Clear disables the button that had focus.

The Windows jump list is also emptied by Clear. That needs a Windows host, so it
is a manual check in `docs/QA.md`.
