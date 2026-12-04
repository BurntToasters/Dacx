# Draft Release Verifier Failure Inventory

`release:verify-draft` must fail closed when:

- Package version or release tag is invalid.
- Local release staging directory is missing or has no artifacts.
- Any required Windows, macOS, or Linux primary artifact is missing.
- The local release directory contains any file outside the exact approved asset set.
- An artifact name contains a different version or an unapproved platform/architecture.
- A checksum sidecar is missing, malformed, or hashes the wrong file.
- A required detached GPG sidecar is missing.
- Windows update manifest or signature is missing, malformed, or names the wrong version/platform/MSI hash.
- GitHub draft is missing, published, points at another tag, or has incomplete assets.
- Remote asset names differ from local staged names.
- A platform proof report is missing, malformed, stale, skipped, or not marked `releaseProof`.
- A proof report belongs to another platform or version.
- A proof report uses a legacy schema or is bound to different artifact bytes.
- A proof report omits its required top-level version/status/releaseProof fields
  and tries to smuggle the version through nested check metadata.
- A report is written only after all checks finish, so failure output cannot be audited.
- Repeated verification changes or deletes prior evidence.
- A Windows manifest signature is tampered after signing.
- A remote asset advertises a wrong GitHub digest or size despite matching name.
- A detached signature comes from the wrong GPG signer or fingerprint.
- The GPG signer test cannot start gpg-agent because its socket path under a
  long macOS temp folder exceeds the Unix socket limit, so the test fails locally.
- The managed sandbox reports `IPC connect call failed` / `No agent running`
  even with a short `GNUPGHOME`; publication-signature proof must remain failed
  until the test runs with a functioning GPG agent.
- The GPG signer test leaves a gpg-agent running or its temporary keyring on disk.
- A platform proof emitted by the current smoke harness uses its v2 schema and
  is rejected despite containing the required proof checks.

The verifier must write a JSON report and command log, then return nonzero for every
failed or incomplete release proof. It must never publish or mutate the GitHub draft.

## DEB/RPM retirement failure cases

The 1.1.0 release path must also fail closed or sanitize staging when:

- A stale `.deb` or `.rpm` remains in local staging and is included in checksums,
  signatures, an upload, or a mirror.
- The packaging command still invokes `dpkg-deb` or `rpmbuild`, making retired
  formats a prerequisite for producing the six supported artifacts.
- A local DEB/RPM, checksum line, signature, or related proof report is accepted
  as one of the six supported primary assets.
- A live draft contains a DEB/RPM (including a differently named file with either
  extension) and remote verification reports success.
- A Linux proof matrix still requires package reports for retired formats, or
  omits an AppImage, Flatpak, or tarball report after the retirement.
- The mirror copies retired packages from staging or leaves an old DEB/RPM in the
  destination after a successful mirror.
- The current download table, candidate notes, QA instructions, or legacy
  installation guidance advertises retired downloads or claims they are still
  built.
- Existing installed DEB/RPM package detection is removed, so users of an older
  install lose package-specific update guidance.
- Any existing release verification gate is weakened while narrowing the asset
  set from eight artifacts to six.
