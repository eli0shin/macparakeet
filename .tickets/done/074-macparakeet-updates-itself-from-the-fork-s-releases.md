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
- Do not document runner, Xcode, or SDK versions in docs or READMEs, and do
  not treat such a statement as a rule. When a newer version is out, upgrade.

## Decisions so far

- Ticket `031` removed Sparkle and said users update by downloading the DMG.
  Eli has now decided the app updates itself; the Sparkle/appcast removal
  stands, and self-update uses GitHub Releases plus `install.sh` instead.
- Install location (Eli, 2026-12-17, replacing the earlier choice to stay in
  `/Applications`): MacParakeet installs and updates in `~/Applications`, as
  Horde and AeroSpace do. "we had this issue with Horde where auto update
  couldn't run because it needed sudo in order to install to the root
  applications folder"; on his work Mac `/Applications` is "not ... writable
  for the user". Ticket `079`.
- One PR delivers the feature (Eli: "Get a PR out"). Eli takes it through a
  real release himself after merge ("I'll have to get this through a release").

- Checksum rollout (Eli, answering the question on PR #87): accept the gap.
  PR #87 merges as is; the plain `curl … | bash` install may fail on the
  missing `MacParakeet.dmg.sha256` until the next release publishes it. No
  checksum is uploaded to an existing release, the `release.yml` change is not
  split out, and `install.sh` does not skip the checksum when it is missing.

- Stuck release (Eli, answering q2 after CI on `main` got no macOS runner for
  hours): "horde has been getting releases out no problem and getting runners.
  what macos runner verdion are we using? try running the same version as horde
  and add the rerun workflow". Ticket `078`. He did not approve uploading a
  checksum to `v0.7.54`, so the earlier decision stands: nothing is uploaded
  to an existing release.

- Runner and toolchain version (Eli, answering q3): move to `xcode-27` and
  the newest Xcode on it. "that is not a rule. documenting things like runner
  version is bullshit ... obviously with a newer version out we upgrade".
  The macOS 26 SDK / Xcode 26.5 statement in `scripts/ci/README.md` was never
  a rule; remove it and do not replace it with another pinned runner, Xcode,
  or SDK version in the docs.

- PR #90 (ticket `078`) merges now, without waiting for its Swift job to get a
  macOS runner (Eli: "just merge the ... pr"). At merge time the job had never
  run on the head and the orchestrator had not reviewed it.

- Existing `/Applications` copy (Eli, 2026-12-17): not handled. "I'm gonna
  delete ... the copy from the root applications. On both computers. It's not
  a big deal. Stop chasing this ... case." Ticket `079` only installs and
  updates in `~/Applications`; it does not remove, detect, migrate, or print
  messages about a copy in `/Applications`. This overrides those lines of the
  ticket.

## Not yet specified

- Nothing open.

## Out of scope

- A settings toggle or configurable interval for update checks.
- Release-notes UI.

## Children

- `075`: app and CLI update themselves from GitHub releases. Done, PR #87, `9a7e7224`.
- `076`: stabilize the flaky `DevEchoAssetsTests` temp directory cleanup (flaky on `main`, reported by the `075` worker). Done, PR #89, `7efcab8c`.
- `077`: stabilize the flaky packaged launch smoke resource-bundle failure test (flaky on `main`, reported by the `075` worker). Done, PR #88, `41c226bc`.
- `078`: CI and release use Horde's macOS runner and re-run unacquired jobs. Done, PR #90, `26b0cc11`.
- `079`: install and update MacParakeet in the user's Applications folder. Done, PR #91, `d950e6c8`.

## Earlier resolution (reopened for `079`)

All children are done. Release `v0.7.55` was published from `26b0cc11` on 2026-12-17 by release run `50085708732` on the `xcode-27` runner, with `MacParakeet.dmg` and `MacParakeet.dmg.sha256`; it is the first release that carries self-update. The documented `curl … | bash` install, run against an isolated home and applications folder, installed 0.7.55 with a valid signature, Gatekeeper acceptance, the bundled `install.sh`, and the CLI link. Not yet observed: an installed 0.7.55 updating itself, which needs a later release to exist.

## Resolution

All children are done. Release `v0.7.56` was published from `d950e6c8` on 2026-12-18 with `MacParakeet.dmg` and `MacParakeet.dmg.sha256`; it installs and updates in `~/Applications` with no `sudo`. The documented `curl … | bash` install, run against an isolated home, installed 0.7.56 into `~/Applications/MacParakeet.app` with a valid signature, Gatekeeper acceptance, a bundled `install.sh` that contains no `sudo`, and the CLI link. Not yet observed: an installed release updating itself, which needs a release after `v0.7.56`.
