# Portable Linux libmpv failure inventory

Before changing Linux build or bundle code, the portable libmpv flow must reject
or prevent these failures:

1. A pending, malformed, stale, or hash-mismatched release report or archive
   must not be used; it must not fall back to the build host's `libmpv`.
2. A resolver result for another platform, or one missing `libmpv.so.2`, a
   required header, the source report, receipt, or legal notice must fail
   before build/package output is accepted.
3. A verified source file must not be replaced by an old build-tree copy, a
   host SONAME, or an unverified cache entry during staging.
4. The plugin compile/link path and installed bundle must use the same verified
   `linux-x64` library; missing headers or an unusable pkg-config link must
   stop configuration/build.
5. Runtime probing and `MediaKit.ensureInitialized` must choose the bundled
   library before a same-named host library, while retaining host SONAME
   discovery for old installed packages and development fallback.
6. Missing or unresolved non-system `DT_NEEDED` dependencies, absent `ldd` or
   `patchelf`, or failed RPATH updates must stop portable staging.
7. GTK, GLib, graphics drivers, and other runtime-provided libraries must stay
   host/runtime supplied; bundled `libssl.so.3` or `libcrypto.so.3` must not
   accidentally override the Flatpak runtime's OpenSSL ABI.
8. Source report, file receipt, license/copyright notices, and third-party
   references must not be dropped from tar, AppImage, or Flatpak staging.
9. A stale bundle from a previous build must not satisfy the new pin or hide a
   missing library, and repeated staging must remain deterministic.
10. Portable staging must leave a machine-readable, repeatable evidence report
    that binds the selected version, source receipt, staged library, and checks.
11. The actual pinned builder probe strings `mpv v0.42.0` on Linux/Windows and
    `mpv v0.42.0-dirty` on macOS must be accepted; the missing `v`, another
    release, malformed suffix, or `-dirty` off macOS must fail closed.
12. `mpv.pc` must advertise the client API version derived from the verified
    `client.h` macro (`MPV_MAKE_VERSION(2, 6)` becomes `2.6.0`), never the mpv
    product version `0.42.0` or libmpv archive release version `9.0.2`.
13. Staging must validate the resolver result before replacing the final
    directory, stage in a temporary sibling, and only replace a recognized
    Dacx-owned stage. Unknown existing destinations, symlink destinations,
    failed resolver validation, and failed final validation must preserve the
    existing destination byte-for-byte; no other destination may be deleted.
14. Repeating a successful stage must be deterministic, and CMake must
    reconfigure when `.libmpv` or the staging script changes so a stale staged
    version cannot be reused after a pin update.
15. Missing, malformed, duplicate, or unsupported client API macros must fail
    staging instead of generating a guessed pkg-config version.
16. Repeated package/Flatpak bundling must preserve the exact pinned
    `libmpv.so.2` bytes. A realistic `patchelf` mutation mock must prove
    `$ORIGIN` updates are applied to the executable and other vendored shared
    libraries while leaving libmpv untouched, then the resolver receipt hash
    must pass again after each bundle pass.
17. The checkout or build directory contains a space or sits under a symlinked directory (for example `/home` -> `/var/home`): the stage script writes `mpv.pc` with a canonical, space-escaped prefix, so CMake must compare pkg-config's answer against the canonical stage path after unescaping it. A raw string comparison aborts every such build with "pkg-config did not resolve Dacx's verified libmpv stage"; a host libmpv must still be refused.
