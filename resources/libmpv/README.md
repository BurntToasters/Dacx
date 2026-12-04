# Pinned libmpv

`npm run get:libmpv` installs the libmpv release pinned by [`.libmpv`](../../.libmpv)
into `resources/libmpv/<os>/<arch>/` (`macos`, `linux`, `win` × `arm64`, `x64`).
The binaries are not committed. Every installed file is verified against the
tracked [`checksums.json`](checksums.json).

| Command | Purpose |
| --- | --- |
| `npm run get:libmpv` / `npm run libmpv:ensure` | Fetch the host targets that are missing or modified; verified targets are left alone. |
| `npm run get:libmpv:all` | The same for all six targets. |
| `npm run libmpv:check` / `libmpv:check:all` | Verify installed files only. No network, no 7-Zip. |
| `npm run get:libmpv:update` | Download all six targets, regenerate `checksums.json`, and install them. Add `-- --version x.y.z` to move `.libmpv` to a new `libmpv-x.y.z` release, then review the printed hash diff and commit `.libmpv` and `checksums.json`. |

Each target directory holds `files/` (library, headers, license notices), the
exact `source-report.json` from the release, and a `source-receipt.json`.
Extraction needs 7-Zip; `npm run setup:<mac|win|linux>` installs it.
