# macOS libmpv framework failure inventory

Enumerated before implementation per `AGENTS.md`.

- The production `.libmpv` pin is missing, malformed, pending publication, or has an invalid report digest; preparation must fail before network access or framework replacement.
- Either resolver target fails, resolves a target different from `macos-arm64` or `macos-x64`, or returns missing, empty, symlinked, or out-of-tree files.
- The arm64 and x64 results disagree on version, commit, report digest, source report bytes, public headers, legal notices, or report-pinned archive digests.
- The source report or either receipt is absent, malformed, or does not bind the target, version, commit, report, archive, library, headers, and notices.
- An input library has the wrong CPU architecture, an unsupported extra architecture, malformed Mach-O data, or cannot be combined with the other target.
- `lipo` creates a framework binary missing arm64 or x86_64, or `install_name_tool` leaves an absolute or architecture-specific install name instead of the framework `@rpath` name.
- The lipo/install-name edits invalidate an input Mach-O signature and macOS refuses to load the pre-link framework; sign the completed local framework ad hoc and verify it before linking so final app signing can re-sign it.
- The framework lacks a valid versioned layout, Info.plist, module map, umbrella header, client/render headers, or a path expected by `media_kit_video`; Swift cannot import `Mpv` or link `-framework Mpv`.
- The generated XCFramework lacks one universal macOS slice, the `.symlinks/mpv/macos` path is absent or points elsewhere, or CocoaPods cannot embed the framework.
- Release notices, source report, source receipts, or input hashes are missing from the framework resources that CocoaPods copies into the signed app.
- Old media_kit frameworks remain vendored or embedded beside Dacx's single static-dependency Mpv framework.
- A partial assembly replaces a previous valid framework, leaves temporary/staging content, or a failure is mistaken for a successful build.
- Direct Flutter `run`/`build` bypasses preparation, or the npm build bypasses it, so either path can link stale or missing native files.
- The assembly E2E fixture archive is absent, unsafe, or has the wrong architecture; the fixture output is mistaken for a production pin or retained in the production framework path.
- The E2E does not verify the produced binary architectures/install name, Swift module import, expected symlink, embedded notices/provenance, legacy-framework exclusion, and a repeatable artifact receipt.
- Xcode lives outside `/Applications` (set by `XCODE_DIR` in `.env` or `DEVELOPER_DIR`) while `xcode-select` points at the Command Line Tools. Preparation must use the same developer directory as `check:mac:toolchain` and `flutter-build-macos.js`, whether it runs from `build:mac`, from CocoaPods (cwd `macos/`, `.env` not in cwd), or directly with `--verify`; otherwise `xcodebuild -create-xcframework` fails with "requires Xcode, but active developer directory ... is a command line tools instance".
- An explicit `DEVELOPER_DIR` set by the caller must win over `XCODE_DIR`, and an `XCODE_DIR` without `usr/bin/xcodebuild` must fail with the resolved path rather than silently falling back to `xcode-select`.
