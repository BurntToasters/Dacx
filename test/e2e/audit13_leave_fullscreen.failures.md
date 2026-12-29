# Leaving fullscreen during the animation: failure modes

Written before the code, per AGENTS.md. macOS ignores a request to leave
fullscreen while the window still animates into it. Dacx waits for the end of
that animation, but not for ever, and a late "left fullscreen" event from the
switch before ended the wait at once. The request was lost and the window
stayed in fullscreen. It showed up on a GitHub Mac on 2026-12-29.

- M31.1 The animation takes longer than Dacx waits, and Escape is lost.
- M31.2 The event of the previous switch comes late, and Escape is lost.
- M31.3 Dacx leaves fullscreen again later, although the user entered it anew.
- M31.4 The controls show windowed mode while the window is in fullscreen, or the reverse.
