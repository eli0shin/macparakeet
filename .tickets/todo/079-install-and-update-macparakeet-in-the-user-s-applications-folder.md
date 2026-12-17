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
- A copy left in `/Applications` is removed when that needs no `sudo`;
  otherwise it is left in place and the script says so, as the references do.
- `~/.local/bin/macparakeet-cli` points at the CLI in the `~/Applications` app.
- Everything that names the install location follows: the app's and CLI's
  update code, the restart, tests, `README.md`, and `docs/distribution.md`.

Find out what happens to a user's existing setup when the app moves from
`/Applications` to `~/Applications` (macOS privacy permissions such as
microphone, screen recording and accessibility, and launch at login) and
report it to the orchestrator with evidence. Do not add handling for it
without asking.

## Acceptance criteria

- [ ] A fresh `curl … | bash` install lands in `~/Applications/MacParakeet.app`
      without `sudo`, including when `/Applications` is not writable.
- [ ] `stage`, `swap`, and the restart work when `/Applications` is not
      writable, and the restarted app is the `~/Applications` copy.
- [ ] An app running from `/Applications` updates into `~/Applications`; the
      `/Applications` copy is removed when possible without `sudo`, and
      otherwise left with a message saying so.
- [ ] The CLI link points at the `~/Applications` app after install and after
      update.
- [ ] Installer tests cover these cases with isolated paths, including a
      stand-in for a non-writable `/Applications`, and never touch the real
      `/Applications`, `~/Applications`, or home.
- [ ] No `sudo` remains in `install.sh`.
- [ ] Docs describe the new location.
- [ ] The permissions and launch-at-login findings are reported.
