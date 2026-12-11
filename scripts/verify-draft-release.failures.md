# Draft verification fixture isolation

- Publication E2Es fail before exercising GPG when they hardcode a writable
  `/tmp` outside the runner's assigned scratch directory.
- A long GPG home prevents the agent from creating its Unix socket.
- Sandbox configuration must not require relaxing filesystem permissions.

Existing publication/signature E2Es reproduce the first failure with read-only
`/tmp`. Allow `DACX_TEST_GPG_HOME_ROOT` to name a short scratch directory; keep
the default short POSIX path for normal developer runs.
