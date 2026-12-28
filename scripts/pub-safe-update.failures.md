# Pub publish-age gate failure modes

`npm run update:pub` (part of `npm run u` and `npm run u2`) upgrades Dart
packages but refuses versions published to pub.dev less than 72 hours ago. A
local proxy hides young versions from `dart pub upgrade`, so the solver falls
back to an older eligible version. These cases must not happen:

1. A direct or transitive package younger than 72 hours reaches `pubspec.lock`.
2. The boundary is wrong: exactly 72 hours is allowed, one second less is not.
3. A version with a missing or invalid publish time is treated as old enough.
4. A young version that is already locked is downgraded or blocks the update.
5. A package bypasses the proxy (`hosted: https://pub.dev` in `pubspec.yaml`)
   and is accepted although its age was never checked.
6. A package from another registry is accepted.
7. A Git dependency on a branch silently moves to a new commit.
8. pub.dev errors or malformed responses are treated as "nothing to block".
9. The proxy URL leaks into `pubspec.lock`.
10. The real lockfile changes during a dry run or after any failure.
11. The locked archive differs from the one that was checked, and the new
    lockfile stays installed. Verification must fail and restore the old bytes.
12. A lockfile edit made while the update runs is overwritten.
13. Two updates run at once, or a failed run deletes another run's lock.
14. An override works without a reason, or also lets other young packages in.
15. A mistyped option is ignored and the update runs without it.
16. The update runs on a Dart SDK other than the one fvm pins for this project.
17. The temporary workspace or its package cache is left behind.
18. `u`, `u2`, setup, or the test suite resolves packages without the gate.

Not covered: `fvm flutter pub add`, a manual `fvm flutter pub upgrade`, and the
`fvm` CLI install itself. To add a package behind the gate, edit `pubspec.yaml`
and run `npm run update:pub`.
