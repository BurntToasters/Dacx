# Install Dacx
This is a quick writeup on how to install Dacx on Windows, macOS, and Linux:

### Windows:
* **x64:** Download and run the latest `.MSI` x64 installer **[HERE](https://github.com/BurntToasters/Dacx/releases/latest/download/Dacx-Windows-x64.msi)**.
* **arm64:** Dacx does not have a native arm64 version for Windows, however installing the x64 `.MSI` installer should work: **[x64 Installer](https://github.com/BurntToasters/Dacx/releases/latest/download/Dacx-Windows-x64.msi)**.

### macOS:
* **Universal (x64 and arm64):** Download the latest `.DMG` release and move `Dacx.app` into your `/Applications` folder. Download the DMG **[HERE](https://github.com/BurntToasters/Dacx/releases/latest/download/Dacx-macOS.dmg)**.
  * **IMPORTANT:** The Dacx auto-updater **ONLY** works if the application is inside the main `/Applications` folder.

### Linux:
**Recommended:** AppImage + [AppManager](https://github.com/kem-a/AppManager).

1. Download the latest AppImage **[HERE](https://github.com/BurntToasters/Dacx/releases/latest/download/Dacx-Linux-x86_64.AppImage)**.
2. Install [AppManager](https://github.com/kem-a/AppManager) (double-click its AppImage or follow their docs).
3. Open the Dacx AppImage with AppManager (or drag it into AppManager) to install desktop integration and manage updates.

AppManager can keep AppImages updated in the background (including optional GitHub-aware update checks). Dacx itself has **no** in-app Linux self-updater, but as previously stated if you input this repo's GitHub URL into the app's update section in AppManager, you will have AppImage updates!

**Playback dependencies:** the x64 AppImage, tarball, and Flatpak bundle the
verified `libmpv.so.2` and its non-system playback dependencies next to the app,
so they start without a host libmpv package. Startup opens the bundled library
by its exact path; older DEB/RPM installs without one continue to be detected
through their system library.

* **Flatpak (x64, optional sideload):** **[`.flatpak`](https://github.com/BurntToasters/Dacx/releases/latest/download/Dacx-Linux-x86_64.flatpak)**; GitHub sideload only (not Flathub). `flatpak install --user …`; reinstall to update. Bundles libmpv inside the sandbox.
* **Generic tarball (x64):** **[TAR.GZ](https://github.com/BurntToasters/Dacx/releases/latest/download/Dacx-Linux-x86_64.tar.gz)**; unpack and run; replace the tree to update. Bundles libmpv like the AppImage.

#### Existing DEB/RPM installations

Dacx no longer builds or publishes DEB/RPM packages starting with 1.1.0. Older
installed packages remain recognized by the app, which shows migration guidance
instead of a package download link. Remove the old package with your distro's
package manager, then install the AppImage, Flatpak, or tarball above. Older DEB
and RPM builds depend on your distro's `libmpv2` or `mpv-libs` package.

Maintainers resolve native playback files for Windows x64, universal macOS,
and Linux x64 from the builder release pinned in `.libmpv`. Its `9.0.2` label
is the builder release number; it is separate from the required runtime
FFmpeg 9.0.2 and mpv `mpv v0.42.0` probe string. Windows CMake stages the verified DLL
through Dacx's local media_kit provider, macOS CocoaPods assembles the arm64
and x86_64 resolver payloads into a universal Mpv.framework, and Linux CMake
stages `libmpv.so.2` beside the runner. Release proof checks the actual loaded
package path and exact runtime versions on every platform.

The report digest in `.libmpv` is pinned to the exact bytes of the locally
validated `libmpv-9.0.2` builder report. Once the matching report and target
archives are published, normal downloads verify those bytes and hashes before
extraction. Missing or mismatched assets still fail closed; builds do not fall
back to host libmpv. See
[`Native runtime dependencies`](NATIVE_DEPENDENCIES.md#libmpv--ffmpeg-pinning-and-refresh)
for downloader commands, cache controls, receipt-based refresh, retained
legal/source files, and package verification details.

**ARM64:** There is no support for Linux arm64 on Dacx. This is not a priority of mine due to the low user-base of arm64 linux. If this project gets popular and it becomes a widely requested feature, it may be something I would look into.
