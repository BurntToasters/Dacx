# Native runtime dependencies

Dacx ships as a Flutter desktop app with platform-specific native pieces. In
addition to the Dart packages listed in `build/THIRD_PARTY_NOTICES.txt`, builds
typically bundle or depend on:

| Component | Role | Typical license |
| --------- | ---- | ---------------- |
| **libmpv** (via media_kit) | Playback engine | GPLv2+ / LGPL (build-dependent) |
| **FFmpeg** (via libmpv) | Demux/decode | LGPL/GPL (build-dependent) |
| **Flutter engine** | UI runtime | BSD-style (see Flutter SDK) |
| **nativeapi** (Linux tray) | System tray via StatusNotifier over D-Bus | MIT |
| **Mozilla CA bundle** (`assets/cacert.pem`) | Extra TLS roots on Windows (with OS store) via `trusted_http.dart` | MPL-2.0 (Mozilla roots; see PEM header) |

Refresh the CA bundle from [curl.se’s CA extract](https://curl.se/docs/caextract.html) **manually** when you intend to (`npm run cacert:update`). The script validates the download before overwriting; it is **not** run automatically by `release:*`. Optional: `npm run check:cacert` (strict) or the advisory step in `test:all`.

## libmpv / FFmpeg pinning and refresh

Dacx bundles a locally resolved media_kit provider on all three desktop
platforms. A provider may not silently fall back to a host libmpv in a packaged
app.

| Platform | Provider and source | Runtime proof contract |
| -------- | ------------------- | ---------------------- |
| Windows x64 | Local MIT media_kit provider at libs/windows/media_kit_libs_windows_video; CMake stages the verified win-x64 resolver result | FFmpeg 9.0.2 and mpv `mpv v0.42.0` |
| macOS universal | Local media_kit provider at libs/macos/media_kit_libs_macos_video; mac-libmpv-prepare.js resolves arm64 and x64 targets and assembles Mpv.xcframework | FFmpeg 9.0.2 and mpv `mpv v0.42.0`, with both arm64 and x86_64 slices |
| Linux x64 | BurntToasters/ffmpeg_osx-builder archive through scripts/get-libmpv.js | FFmpeg 9.0.2 and mpv `mpv v0.42.0` |

The `.libmpv` version is the builder release number, not the FFmpeg or mpv version
string reported by the loaded library. Runtime probes report `mpv v0.42.0`;
only macOS may add the exact `-dirty` suffix. The pinned mpv source tag is
[`v0.42.0`](https://github.com/mpv-player/mpv/blob/v0.42.0/MPV_VERSION).
Its `MPV_VERSION` is `0.42.0`; Linux's generated `mpv.pc` instead uses the
client API version `2.6.0`, derived from the verified `client.h` macro
`MPV_CLIENT_API_VERSION MPV_MAKE_VERSION(2, 6)`. The resolver's `9.0.2` archive
version is not an mpv version.
The report digest binds the resolver to
the builder's source commit and per-target archive hashes. Extracted receipts
bind the target library, public headers, legal files, report digest, and archive
digest. `.libmpv` now pins the SHA-256 of the locally validated
`libmpv-9.0.2` report bytes. Once the matching report and target archives are
published, ordinary resolver commands download and verify them. Builds fail
closed while assets are unavailable or their hashes differ; no provider may
use a host or old pub.dev copy as a substitute.

Refresh only from a successful builder report: obtain the exact published
libmpv-report.json bytes, verify that its successful result contains the target
archives being used, and set report_sha256 in .libmpv to the SHA-256 of those
exact bytes. Then run the resolver for every target in the release matrix and
retain its generated source receipt, archive hashes, headers, and notices with
the build. Do not infer runtime FFmpeg/mpv versions from the builder release
number, and do not hand-edit extracted provider payloads.

Windows builds run npm run get:libmpv:win and npm run stage:libmpv:win before
compiling. The local CMake provider repeats staging for direct Flutter build and
run. It validates libmpv-2.dll, libmpv.dll.a, headers, receipt, and notices;
package staging verifies the app-local DLL against the same resolver result.

Linux CMake resolves and verifies the pinned `linux-x64` provider during
configure, then publishes its headers, library, source receipt, and notices to
a temporary sibling before atomically replacing a recognized Dacx stage. An
unknown existing destination is preserved and causes configuration to fail.
Changes to `.libmpv` or the staging scripts trigger CMake reconfiguration.

Mac builds prepare the pinned macos-arm64 and macos-x64 inputs during
CocoaPods integration, then assemble and verify the universal framework,
install name, framework resources, source notices, and both architecture
payloads. Debug may use a single host slice; release apps and package proof
require arm64 and x86_64. The only accepted provider version suffix is -dirty
on macOS because the source build may report it. Windows and Linux require the
exact version strings without a suffix.

Linux build and run commands resolve the linux-x64 target during CMake
configuration, so plugin compilation and playback use the same headers and
libmpv.so.2. Resolve it directly with npm run get:libmpv -- --target linux-x64.
Every platform installs into the gitignored resources/libmpv/<os>/<arch>/
directory of the checkout and verifies each file against the tracked
resources/libmpv/checksums.json, the same model as get:ffmpeg in ROSI. A
verified install is reused with no network access and no 7-Zip; a missing or
modified one is refetched from the pinned release. npm run libmpv:ensure (run
by release:prepare and the mac/Linux build scripts) fetches only what is
missing, npm run libmpv:check verifies without network access, and npm run
get:libmpv:update regenerates checksums.json for a new pin. See
resources/libmpv/README.md. AppImage, tarball, and Flatpak package the library's non-system playback
dependency closure and retain the builder report, receipt, headers, and legal
notices beside the runtime.

NativeLibPolicy in Dart and scripts/native-release-proof.cjs enforce the same
version contract. The candidate-app probe reports the absolute library path
that media_kit loaded, its byte count and SHA-256, and on macOS both universal
slices. It also opens the deterministic AVI, seeks to one second, selects the
fixture SRT cue, and saves a fresh PNG frame. Package proof binds the frame,
both fixture hashes, the installed version, and the smoke run ID. The draft
verifier requires the current package-v3 and desktop-playback-v2 schemas for
every one of the six shipped formats; older receipts cannot certify release.

Refresh the provider by updating the pinned source report, per-target archive
hashes, and matching legal/source receipts together. Then rebuild and run the
real libmpv contract and package playback proof on Windows, universal macOS,
and Linux. Do not change only the runtime version rule or accept a broader
version range. Retain prior verified cache entries; they are content-addressed
and do not replace the current pin.

## Plugin health

| Package | Status | Plan |
| ------- | ------ | ---- |
| `anni_mpris_service` 0.1.0 | Last release 2022-09 (Linux media controls) | Replace with an in-repo MPRIS service on the existing `dbus` package when it next needs changes. |
| `flutter_acrylic` 1.1.4 | Last release 2024-06 (window blur) | Keep while it works; macOS blur already uses `macos_window_utils` directly. |
| `tray_manager` 0.7.0 | 0.8.0 (2026-10-08) changes the API and adds C build hooks | Adopt after it has aged and the tray code is migrated. |
| `dbus` 0.7.x | 0.8 blocked by `desktop_drop`'s constraint | Move when `desktop_drop` allows it. |

Preferences on Windows and Linux are one JSON file rewritten in place by
`shared_preferences`. Dacx moves an unreadable file aside at startup
(`PreferencesRecovery`) and keeps high-churn resume positions in its own
atomically written, merge-on-write `resume_positions.json`. With multiple
instances, other settings still follow last-writer-wins.

## Linux packaging notes

`media_kit_video` **links** libmpv (`DT_NEEDED`). CMake resolves the pinned
builder archive before plugin configuration, so Linux source builds and
portable packages compile against the same verified headers and
`libmpv.so.2`. AppImage and tar bundles store it in `bundle/lib`; Flatpak stores
it in `/app/lib/dacx/lib`. `$ORIGIN/lib` on the runner and `$ORIGIN` on bundled
shared libraries put the local copy ahead of a host SONAME. Dacx's startup
probe opens the sibling `lib/libmpv.so.2` by absolute path and passes that path
to `MediaKit.ensureInitialized`. If that bundled file exists but cannot load,
Dacx reports the missing playback runtime rather than falling back to another
host version. Older package installations without a bundled file still retain
`LIBMPV_LIBRARY_PATH` and system-SONAME detection.

The non-system playback closure (FFmpeg, libass, and related media libraries)
is copied from the pinned library's `DT_NEEDED` graph. GTK/GLib, glibc, display,
GPU-driver, audio-server, and TLS/crypto libraries stay host supplied. In
particular, `libssl.so.3` and `libcrypto.so.3` remain system/runtime libraries;
the Flatpak manifest uses Freedesktop Platform 25.08, whose [runtime manifest
includes OpenSSL](https://gitlab.com/freedesktop-sdk/freedesktop-sdk/-/raw/release/25.08/elements/platform.bst).
The Flatpak launcher keeps the runtime's GTK/GLib/OpenSSL search path and does
not set `LD_LIBRARY_PATH`.

Historical **DEB/RPM** packages (retired in 1.1.0) declared Depends/`Requires`
on distro `libmpv2` / `mpv-libs`; their migration guidance remains in
[`docs/INSTALL.md`](INSTALL.md#existing-debrpm-installations).

If a Flutter plugin's non-system `DT_NEEDED` dependency is missing, the dynamic
loader can abort before Dart starts; the release staging pass checks that
dependency closure. Once Dart starts, the in-app “Playback engine not found”
screen appears if the exact bundled path cannot open, or if an older DEB/RPM
installation has no usable host libmpv.

| Package | libmpv | Tray (StatusNotifier) |
| ------- | ------ | -------------------- |
| **AppImage / tar.gz** | **Bundled** into `bundle/lib` (`libmpv.so.2` + playback deps) | Host GTK/D-Bus panel provides tray host |
| **Flatpak** | **Bundled** into `/app/lib/dacx/lib` (same vendor pass as AppImage/tar) | `--talk-name=org.kde.StatusNotifierWatcher` permission |
| **Linux source build/run** | CMake stages the pinned library in the build bundle | Host GTK/D-Bus panel provides tray host |
| **Historical DEB/RPM** | Declared Depends/`Requires` on `libmpv2` / `mpv-libs` | Host GTK/D-Bus panel provided tray host |

### Building from source (apt)

`npm run setup` (Linux) and CI install GTK/X11/epoxy development headers and
`patchelf`. Linux builds no longer need distro `libmpv-dev` or `mpv`: CMake
resolves the pinned release and supplies its own headers and library. A 7-Zip
command (`7zz`, `7z`, or `7za`) is required to validate and extract the
verified builder archive. `npm run setup:mac`, `setup:win`, and `setup:linux`
install it (`brew install sevenzip`, `winget install 7zip.7zip`, apt `7zip`),
and the resolver also finds the default `Program Files\7-Zip` and Homebrew
locations when they are not on `PATH`. Portable package staging also needs `ldd` and
`patchelf` to collect the non-system dependency closure and set relocatable
RPATHs.

Linux **Flatpak** builds use the Freedesktop Platform/SDK runtimes (GTK, Mesa,
PulseAudio/PipeWire, etc.) from Flathub for the sandbox, plus the vendored
libmpv tree from the Linux bundle. Flatpak is GitHub sideload only (not
published on Flathub).

Windows/macOS **release bundles** include the Flutter engine and media_kit
prebuilt libraries produced by `flutter build`. Exact versions match the pinned
Flutter SDK (`.fvmrc`) and `pubspec.lock` at build time.

Flutter's macOS Swift Package Manager path may warn when a third-party plugin
does not yet publish SwiftPM metadata. Dacx currently relies on Flutter's
CocoaPods fallback for `media_kit_video` / `media_kit_libs_macos_video`; this is
expected until those upstream plugins add SwiftPM support. Build smoke checks
may allow that warning, but a SwiftPM build error is release-blocking.

Windows release artifacts also bundle required MSVC runtime files
(`vcruntime`/`msvcp`) app-local so clean machines can launch without manually
installing the Visual C++ Redistributable first.

For the full text of third-party Dart/Flutter package licenses, see
`THIRD_PARTY_NOTICES.txt` in the release artifact or run `npm run licenses` when
building from source.
