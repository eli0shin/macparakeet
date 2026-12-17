---
Assigned-To: macparakeet@078-ci-and-release-use-horde-s-macos-runner-and-re-run-unacquired-jobs
Tags:
  - ready-for-agent
  - ci-reliability
Parent: 074-macparakeet-updates-itself-from-the-fork-s-releases
Blocked-By: []
---

# CI and release use Horde's macOS runner and re-run unacquired jobs

Implements map `074`, "Decisions so far": Eli's answer on the stuck release.

## Problem

Since about 06:45 UTC on 2026-12-17, GitHub has not handed MacParakeet's macOS
jobs a runner. The Swift job in `ci.yml` is cancelled after 15 minutes with zero
steps and the annotation "The job was not acquired by Runner of type hosted even
after multiple attempts" (PR run `49994960751`, attempts 1-6; `main` runs
`49995332810` and `50023050885`, every attempt). `release.yml` runs only after
CI succeeds on `main`, so no release has been cut from the self-update merge
`9a7e7224`.

MacParakeet's macOS jobs use `runs-on: macos-26` (`ci.yml` lines 64 and 126,
`release.yml` line 27). Horde's macOS job uses `runs-on: xcode-27`
(`~/code/horde/.github/workflows/release-artifacts.yml`), and Eli reports that
"horde has been getting releases out no problem and getting runners."

## What to build

Eli: "try running the same version as horde and add the rerun workflow."

- Move MacParakeet's macOS jobs in `ci.yml` and `release.yml` to the runner
  Horde uses.
- Port Horde's `rerun unacquired` workflow, which re-runs jobs GitHub never
  started: `~/code/horde/.github/workflows/rerun-unacquired.yml`,
  `~/code/horde/scripts/rerun-unacquired` (and its tests, if any), described in
  `~/code/horde/docs/ci.md` "Jobs GitHub never started" and
  `docs/release.md` "One macOS runner". Cover MacParakeet's CI and release
  workflows. A re-run that makes CI on `main` succeed must still lead to the
  release, as a first-attempt success does.

Follow Horde's implementation; do not design a different retry mechanism.

## Acceptance criteria

- [ ] `ci.yml` and `release.yml` macOS jobs run on the same runner label as
      Horde's macOS job.
- [ ] The app still builds, tests, signs, and notarizes on that runner; report
      to the orchestrator if the runner's toolchain cannot build MacParakeet
      rather than working around it.
- [ ] A job GitHub never started is re-run automatically, with Horde's limits.
- [ ] The re-run script has tests like Horde's, and `scripts/ci` tests pass.
- [ ] The docs that describe CI and releases describe the runner and the
      re-run.
- [ ] This PR's own CI gets a macOS runner and passes.

## Resolution

PR #90 squash-merged as `26b0cc11` from head `21093687b352bb6a3651f611b9b3c35dba63e15e` on Eli's instruction, without waiting for CI: the Swift job never got a macOS runner on that head (preflight passed), and the orchestrator ran no independent review; the worker's own reviews approved it. On `xcode-27`, an earlier head's CI got through the full debug build of the app, CLI and tests; the full test suite, CLI smoke, installer checks, signing and notarization had not run there at merge time and first run on `main` and the release after it. Deliberate differences from Horde's re-run rule: a newer release run that was skipped, or cancelled before it had a job, does not count as newer. Per Eli, docs name no runner, Xcode or SDK version.
