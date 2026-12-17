---
Assigned-To: macparakeet@077-stabilize-packaged-launch-smoke-resource-bundle-failure-test
Tags:
  - ready-for-agent
  - ci-reliability
Parent: 074-macparakeet-updates-itself-from-the-fork-s-releases
Blocked-By: []
---

# Stabilize packaged launch smoke resource bundle failure test

## Problem

`test_ci.DownloadableAppVerificationTests.test_packaged_launch_smoke_catches_prefixed_resource_bundle_failure`
in `scripts/ci/test_ci.py` failed once in 6 full-suite runs of

```bash
python3 -m unittest discover -s scripts/ci -p 'test_*.py'
```

observed by the worker on ticket `075`. The assertion that failed was
`assertNotEqual(result.returncode, 0)`: the launch smoke passed when it should
have failed. It did not reproduce in 30 isolated runs on `main` (`2f7f4517`) or
on the `075` branch, which does not touch the script or the test. CI runs this
command on every pull request.

## Unverified hypothesis

`scripts/ci/verify_packaged_app_launch.sh` starts the app, sleeps
`LAUNCH_SECONDS`, and only then checks whether the process has died. Under load
the fixture app may still be alive when the sleep ends, so the script reports a
healthy launch. This is the reporting worker's theory, not a confirmed cause.

## What to build

Reproduce the failure, identify its cause in the test, the script, or the
environment, and fix it there. As in ticket `028`: build a stress loop that
raises the reproduction rate before forming a theory, and do not fix it with
longer sleeps, retries that hide the race, or weakened assertions.

## Acceptance criteria

- [x] A focused loop reproduces the false pass at a useful rate before the fix.
- [x] The root cause is identified with direct evidence.
- [x] The fix does not lengthen sleeps, retry, or weaken assertions.
- [x] The launch smoke still fails a packaged app whose SwiftPM resource bundle
      cannot load, and still passes a healthy one.
- [x] The focused loop passes enough repetitions after the fix to establish
      stability.
- [x] The PR records the pre-fix reproduction rate, post-fix repetitions, and
      the proven root cause.
