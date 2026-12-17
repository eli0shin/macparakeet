---
Assigned-To:
Tags:
  - wayfinder-map
Parent:
Blocked-By: []
---

# MacParakeet updates itself from the fork's releases

## Destination

An installed MacParakeet release keeps itself current from GitHub Releases on
`eli0shin/macparakeet`, the way Eli's other tools do: background polling for
a newer release plus an `update` command. In Eli's words: "Mac Parakeet needs
auto updates ... from our fork", using "basically the same auto-update flow,
having an update command as well as polling in the background for updates.
They use GitHub releases for publishing and polling updates."

## Reference implementations

- Horde: `~/code/horde/docs/release.md`, sections "Installing and updating",
  "Updates" and "The token"; code in `crates/app/src/update.rs`.
- AeroSpace fork: branch `006-app-updates-itself-from-the-fork-releases` in
  `~/code/AeroSpace-006-app-updates-itself-from-the-fork-releases` (commits
  `4fae6c59` through `dbfc650c`): `Sources/AppBundle/update/`, `install.sh`,
  `script/test-install.sh`, `dev-docs/release.md` "Updates". It is a Swift
  menu-bar app like MacParakeet and is the closest model.
- `~/code/repos` and `~/code/code-review-tui`: the `install.sh` + `update`
  command pattern for single binaries.

## Rules every worker follows

- Follow the reference flow; do not invent a different update mechanism.
- GitHub Releases on `eli0shin/macparakeet` stays the only publication target
  (ticket `030`/`031`). No Sparkle, appcast, R2, or Homebrew.
- The app never restarts on its own; it restarts only when the user asks.

## Decisions so far

- Ticket `031` removed Sparkle and said users update by downloading the DMG.
  Eli has now decided the app updates itself; the Sparkle/appcast removal
  stands, and self-update uses GitHub Releases plus `install.sh` instead.
- The app stays installed at `/Applications/MacParakeet.app` (ticket `035`).
- One PR delivers the feature (Eli: "Get a PR out"). Eli takes it through a
  real release himself after merge ("I'll have to get this through a release").

## Not yet specified

- Checksum rollout for PR #87: the new `install.sh` needs
  `MacParakeet.dmg.sha256`, which `v0.7.54` lacks, so the plain install would
  404 between merge and the next release. Asked Eli whether to upload the
  checksum to the latest release before merging, accept the gap, or ship the
  `release.yml` change first. PR #87 does not merge until he answers.

## Out of scope

- A settings toggle or configurable interval for update checks.
- Moving the install location to `~/Applications`.
- Release-notes UI.

## Children

- `075`: app and CLI update themselves from GitHub releases.
- `076`: stabilize the flaky `DevEchoAssetsTests` temp directory cleanup (flaky on `main`, reported by the `075` worker).
- `077`: stabilize the flaky packaged launch smoke resource-bundle failure test (flaky on `main`, reported by the `075` worker).
