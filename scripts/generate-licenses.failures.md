# License generator failure inventory

- Path dependencies are looked up only in the hosted pub cache, so shipped local provider `LICENSE` files are reported missing.
- A path dependency's `.dart_tool/package_config.json` `rootUri` is relative or percent-encoded and resolves to the wrong directory.
- Package config is missing, malformed, or stale; the generator silently loses hosted-package lookup or guesses a path from the package name.
- A package has a LICENSE filename other than the supported candidates, or its path contains spaces/non-ASCII characters.
- A duplicate package name/version is resolved to the wrong installed package location.
- The fix changes hosted dependency, Flutter SDK license fallback, skipped dev packages, warning behavior, ordering, or generated notice output.
- License lookup succeeds in `licenses.json` but the generated `THIRD_PARTY_NOTICES.txt` still omits either path provider's full license text.
