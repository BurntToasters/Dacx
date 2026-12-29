# Seeking with a held key: failure modes

Written before the code, per AGENTS.md. Each press used the last position that
the engine reported. A held key repeats faster than the engine seeks, so most
presses asked for the same place again.

- M26.1 Holding the key for 8 repeats moves less than 8 steps.
- M26.2 The steps still add up although an older seek is reported in between.
- M26.3 Forward and then back does not end where it began.
- M26.4 Holding the key moves past the start or the end of the file.
- M26.5 A press after the engine arrived starts from the old target instead of the position.
- M26.6 A press after the file changed, or after a click on the seek bar, starts from the old target.
- M26.7 A seek that the engine never carries out is remembered for good.
