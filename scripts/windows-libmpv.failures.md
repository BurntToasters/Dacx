# Windows libmpv integration failure inventory

Enumerated before implementation, per `AGENTS.md`.

- The Windows package override or lockfile still resolves a Git checkout or mismatched local plugin version/path.
- The repo-local plugin omits upstream registration sources, headers, or MIT license text, or its CMake stops using the upstream plugin layout.
- Direct `flutter build windows` / `flutter run -d windows` bypasses `resolveLibmpvFiles("win-x64")`, silently falls back to the old mpv-dev archive, or cannot find Node/the resolver.
- The resolver returns the wrong target, an incomplete header set, missing `libmpv.dll.a`, stale/wrong `libmpv-2.dll`, bad notices, or source receipt/report binding; none may be staged or packaged.
- The Windows staging directory is partly written or replaced after a validation failure, leaving consumers a mixed old/new runtime.
- Windows staging removes or alters the upstream ANGLE DLL set/SDK, or the changed 7z handling breaks ANGLE extraction.
- Archive listing/extraction rejects valid Windows path separators or directory metadata, or accepts unsafe paths, links, missing payloads, or unexpected files.
- A stale or tampered release `libmpv-2.dll`, notices, source report, or receipt reaches MSI creation instead of failing first.
- The `media_kit_video` consumer links against `${CMAKE_BINARY_DIR}/libmpv/libmpv.dll.a` but provider output exists only at `dacx-libmpv`.
- The verified package headers exist under `include/mpv/` but not as `${CMAKE_BINARY_DIR}/libmpv/include/client.h`, so `<client.h>` fails in the consumer.
- CMake derives the repository root from an ephemeral `.plugin_symlinks` path and invokes the resolver from the wrong checkout directory.
- A stale legacy `${CMAKE_BINARY_DIR}/libmpv` tree survives pin refresh and the consumer links to it instead of the newly verified provider.
- On a clean Windows build, `media_kit_video` compiles before the provider has staged libmpv or extracted ANGLE, causing missing headers/libraries.
- Newer CMake policy syntax fails with the declared 3.14 minimum, or custom commands lack `VERBATIM` argument handling.
- A real configure/build probe passes only because it asserts source text or mocks CMake; it must configure through the ephemeral plugin symlink and compile a consumer using the expected headers and import-library path.
- Publishing to `--destination` renames and recursively removes an unrelated directory, deleting a sentinel or user-owned files.
- A previously generated SDK containing unrelated extras loses those extras when the provider refreshes its owned files.
- A recognized legacy `${root}/build/windows/x64/libmpv` SDK cannot migrate safely, or an unrelated directory outside that exact location is treated as legacy.
- Concurrent configure/build and package staging operations race while moving the whole SDK directory, leaving it absent or mixing generations.
- The normal staged runtime omits notices/source receipts from the built bundle/MSI, or duplicates/conflicts with Dacx's own legal files.
- The E2E fixture cannot reproduce successful Windows staging and stale-DLL rejection with a real 7z payload and retained JSON evidence.
