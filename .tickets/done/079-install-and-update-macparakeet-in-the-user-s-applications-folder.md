---
Assigned-To: macparakeet@079-install-and-update-macparakeet-in-the-user-s-applications-folder
Tags:
  - ready-for-agent
Parent: 074-macparakeet-updates-itself-from-the-fork-s-releases
Blocked-By: []
---

# Install and update MacParakeet in the user's Applications folder

Implements map `074`, "Decisions so far": install location.

## Problem

MacParakeet installs to and updates in `/Applications/MacParakeet.app`. On
Eli's work Mac `/Applications` is not writable by the user, so self-update
cannot run there: `install.sh`'s update modes never use `sudo` and fail with
"Can't write to /Applications; update with the installer instead". Horde had
this same failure and fixed it by living in `~/Applications`.

## What to build

Install and update MacParakeet in `~/Applications/MacParakeet.app`, the way
Horde and the AeroSpace fork do. References:

- Horde: `~/code/horde/docs/release.md` "`install.sh`" steps 5-7 and
  "Updates"; `~/code/horde/install.sh`.
- AeroSpace fork: `install.sh` and `dev-docs/release.md` "Updates" on branch
  `006-app-updates-itself-from-the-fork-releases`
  (`~/code/AeroSpace-006-app-updates-itself-from-the-fork-releases`).

Follow them:

- The install, the update's `stage` and `swap`, and the restart need no `sudo`
  or admin rights at any step.
- `~/Applications` is created when missing.
- An update always goes into `~/Applications`, wherever the running copy is:
  a MacParakeet running from `/Applications` updates into `~/Applications` and
  restarts from there.
- Nothing deals with an existing `/Applications` copy: no removing or detecting
  it, no message about it, no tests or docs for it. Eli deletes
  `/Applications/MacParakeet.app` by hand on his Macs (Eli, via the
  orchestrator, 2026-12-17; this replaces the references' removal step).
- `~/.local/bin/macparakeet-cli` points at the CLI in the `~/Applications` app.
- Everything that names the install location follows: the app's and CLI's
  update code, the restart, tests, `README.md`, and `docs/distribution.md`.

The worker reported what it found about macOS privacy permissions and launch
at login after the move; no further investigation, and no handling for either.

## Acceptance criteria

- [ ] A fresh `curl … | bash` install lands in `~/Applications/MacParakeet.app`
      without `sudo`, including when `/Applications` is not writable.
- [ ] `stage`, `swap`, and the restart work when `/Applications` is not
      writable, and the restarted app is the `~/Applications` copy.
- [ ] An app running from `/Applications` updates into `~/Applications` and
      restarts from there; nothing touches or reports on the `/Applications`
      copy.
- [ ] The CLI link points at the `~/Applications` app after install and after
      update.
- [ ] Installer tests cover these cases with isolated paths and never touch
      the real `/Applications`, `~/Applications`, or home.
- [ ] No `sudo` remains in `install.sh`.
- [ ] Docs describe the new location.

## Resolution

PR #91 squash-merged as `d950e6c8` from reviewed head `6822a0c908cd697d9f1db93d835dbe629b0fed2b`. CI passed on that head, including the full test suite (the Swift job needed several re-runs before a macOS runner took it), and independent review approved it with no findings. MacParakeet now installs and updates in `~/Applications/MacParakeet.app` with no `sudo`; per Eli's decision in map `074`, a copy in `/Applications` is not detected, removed, or mentioned. Release 0.7.55 updates with the installer it shipped with, so its next update still targets `/Applications`.
