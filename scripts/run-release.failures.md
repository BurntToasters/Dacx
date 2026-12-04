# `release:<os> -- --skip-check` failure modes

`npm run release:<win|mac|linux> -- --skip-check` is the Zinnia/ROSI shortcut
for `FORCE_UPLOAD=1`: it lets the draft step accept a draft that targets
another commit, without editing `.env`.

1. `FORCE_UPLOAD=1` leaks into preparation. `release:prepare` runs `test:all`,
   including the draft-release E2E tests, which must run without it.
2. Without `--skip-check`, the runner injects `FORCE_UPLOAD`. A value the
   operator already set in the environment or `.env` must still pass through
   unchanged.
3. A mistyped flag (`--skipcheck`, `--skip-checks`) is ignored and the release
   runs with the commit check on, or worse, an unknown flag is forwarded.
   Unknown flags must fail before any step runs.
4. A missing, extra, or unknown platform runs some other chain. It must fail
   before any step runs.
5. A failed step does not stop the chain, or the runner exits 0. The first
   failure must stop it with that step's exit code, and the continuation must
   never run after a failed preparation.
6. The flag only works in one position. npm appends `-- --skip-check` after
   the platform; either order must work.
7. Windows: `npm` is `npm.cmd`, which `spawnSync` cannot start without a
   shell. Under npm, run npm's own CLI (`npm_execpath`) with Node instead.
8. The release chains drift from the documented order: macOS checks the
   toolchain before preparing, Windows creates the draft, macOS/Linux wait
   for it.
