# Dialog layout and Settings keyboard: failure modes

Written before the code, per AGENTS.md. Update dialogs and Settings rows
overflow in a small window or with large system text. Escape does not leave
the licences page. The multiple-windows hint keeps a stale shortcut. The About
tile looks up the version on every rebuild.

- M43.1 The update-available dialog overflows, hides a button, or leaves notes unreachable at 480x320, 640x480 or 900x600 with text scale 1.0 to 2.25.
- M43.2 The download-progress dialog overflows or hides Cancel at those sizes and scales.
- M43.3 The failed-update dialog overflows, hides a button, or leaves a long path unreachable at those sizes and scales.
- M43.4 At a normal window and text scale the three update dialogs no longer show the same title, body and actions.
- M43.5 Escape on the open source licences page does not return to Settings.
- M43.6 After licences close, a second Escape does not close Settings.
- M43.7 Escape does nothing after a click into the licences page.
- M43.8 After opening one package licence, Escape does not go back one level (narrow: package list, then Settings).
- M43.9 Settings overflows at 480x320, 640x480 or 900x600 with text scale 1.0 to 2.25.
- M43.10 At normal text scale a Settings row no longer keeps the title and control on one line when the window is wide enough.
- M43.10 In the wide layout a small control sits in the middle of the row, a wide control does not keep its right edge at the row content edge, or the text does not get all the remaining width.
- M43.11 After the keyboard shortcuts dialog closes, the Allow multiple windows hint still names the old New Window keys.
- M43.12 Rebuilding Settings starts the About version lookup again, the lookup count is not one per screen, or the subtitle shows "..." after the first result.
