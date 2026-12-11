# `mac-entitlement-check.sh` failure modes

`scripts/mac-entitlement-check.sh <bundle> <must-have|must-not-have> <key>` reads
the signed entitlements of a bundle and checks one key. The old checks ran
`codesign ... | grep -q`, which can misreport and can pass silently.

1. The key appears early in a large output. `grep -q` exits on the first match,
   `codesign` gets SIGPIPE, and under `pipefail` the pipeline reports failure.
   The check then says "missing" when the key is present. The helper must capture
   the output first, then match it.
2. `codesign -d` fails (unsigned or unreadable bundle). A `must-not-have` check
   must not pass silently. The helper must exit non-zero with an error on stderr.
3. Key absent: `must-have` must fail, and `must-not-have` must pass.
4. Key present: `must-not-have` must fail, and `must-have` must pass.
5. A missing argument or an unknown mode must print usage, exit 2, and run no
   check (`codesign` must not be called).
6. A `tool | grep -q` pipeline must not remain in `scripts/*.sh`. `shellcheck -S
   warning` must report nothing on the three scripts (skipped when shellcheck is
   not installed). A plain text scan of `scripts/mac-codesign.sh` and
   `scripts/mac-reset-launch-services.sh` must find no `| grep -q`.
