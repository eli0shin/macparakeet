---
Assigned-To: macparakeet@076-stabilize-dev-echo-assets-test-temp-directory-cleanup
Tags:
  - ready-for-agent
  - ci-reliability
Parent: 074-macparakeet-updates-itself-from-the-fork-s-releases
Blocked-By: []
---

# Stabilize dev echo assets test temp directory cleanup

## Problem

`scripts/ci/test_dev_echo_assets.py` (`DevEchoAssetsTests`) is flaky on `main`.
The worker on ticket `075` reproduced it on an unmodified export of `2f7f4517`:
2 of 6 runs of

```bash
python3 -m unittest discover -s scripts/ci -p 'test_*.py'
```

errored with `OSError: [Errno 66] Directory not empty` during
`TemporaryDirectory` cleanup, once in
`test_explicit_opt_out_warns_and_removes_stale_model` and once in
`test_runtime_probe_blocks_broken_model_and_accepts_working_runtime`. CI runs
this same command on every pull request (`.github/workflows/ci.yml`).

## Reported cause

`scripts/dev/run_app.sh` ends by launching the app in the background
(`nohup open "$APP_BUNDLE" … >"$LOG_FILE" 2>&1 &`, line 227). In the test,
`nohup` is a stub that appends to `<temp>/calls`, and the log redirect also
lands inside the temp directory. The backgrounded stub can still be writing
after `run_app.sh` returns, so the test's `self.temp.cleanup` races it.

Confirm this with direct evidence before fixing.

## What to build

Remove the race so the test's temp directory is quiescent before cleanup. As in
ticket `028`: correct the governing seam; do not hide the race with retries,
`ignore_cleanup_errors`, arbitrary sleeps, or weakened assertions.

## Acceptance criteria

- [ ] A focused loop reproduces the cleanup error at a useful rate before the
      fix.
- [ ] The root cause is confirmed with direct evidence.
- [ ] The fix does not ignore cleanup errors, retry, sleep, or weaken
      assertions.
- [ ] The focused loop passes enough repetitions after the fix to establish
      stability.
- [ ] `scripts/dev/run_app.sh` behaves the same for a developer running it.
- [ ] The PR records the pre-fix reproduction rate and post-fix repetitions.
