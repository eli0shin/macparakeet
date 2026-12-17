---
Assigned-To: macparakeet@075-app-and-cli-update-themselves-from-github-releases
Tags:
  - ready-for-agent
Parent: 074-macparakeet-updates-itself-from-the-fork-s-releases
Blocked-By: []
---

# App and CLI update themselves from GitHub releases

Implements map `074` ("Destination", "Rules every worker follows", "Decisions
so far"). Read the reference implementations the map names before designing;
AeroSpace's `006` branch is the closest model (Swift, menu-bar app, `install.sh`
with `stage`/`swap` modes).

## What to build

Port the Horde/AeroSpace update flow to MacParakeet:

- **The script does the work.** Extend the repository-root `install.sh`
  (ticket `035`) with update modes, as AeroSpace's `AEROSPACE_UPDATE=stage|swap`
  and Horde's `HORDE_UPDATE`: `stage` downloads a given version and checks it
  exactly as an install does into a per-version staging folder under the app's
  Application Support, leaving the installed app alone; `swap` re-checks the
  staged app and swaps it in for `/Applications/MacParakeet.app`. The plain
  `curl … | bash` install keeps working as today. Checks follow the reference
  (checksum, signature, bundle identifier, version); add whatever release asset
  the checks need (e.g. a `.sha256`) to `release.yml`.
- **The app carries the script.** Release builds bundle `install.sh` in
  `Contents/Resources` and run that copy for updates.
- **Background checks.** An installed release checks `releases/latest` at
  launch, hourly, and after wake, quietly retrying when offline, using the
  GitHub CLI's token when available exactly as the references do. When a newer
  release's assets are up, it stages it in the background without asking.
- **Restart to update.** Once staged, the menu bar menu says the version is
  ready with a **Restart to update** item. Restart to update re-checks for a
  newer release first, swaps, and relaunches MacParakeet on the new version.
  It quits through the app's normal Quit path, so existing quit behavior
  (e.g. around an active recording) is preserved. The app never restarts on
  its own.
- **`macparakeet-cli update`.** Checks, downloads unless already staged, swaps,
  and restarts a running MacParakeet on the new version; says when it is
  already up to date; exits non-zero on failure. Record it in
  `Sources/CLI/CHANGELOG.md`.
- **Only installed releases update.** Debug builds, `scripts/dev/run_app.sh`,
  development CI artifacts, and other non-release builds (e.g. version
  `0.0.0`) never check, and `update` says why.

## Acceptance criteria

- [ ] `install.sh` stage/swap modes are tested against stand-in releases with
      isolated temp paths (`file://` release URLs as in AeroSpace's
      `script/test-install.sh`), never touching the real `/Applications` or home.
- [ ] The plain `curl -fsSL …/install.sh | bash` install and its existing tests
      still pass.
- [ ] Release builds carry `install.sh`; signing, notarization, and DMG
      verification still pass; `release.yml` publishes any asset the checks need.
- [ ] Background check timing, offline retry, version comparison, release
      readiness, token handling, and non-release-build gating are unit tested.
- [ ] The menu bar shows the ready version and Restart to update.
- [ ] `macparakeet-cli update` works and is documented in the CLI changelog.
- [ ] `docs/distribution.md` describes the update flow.

## Resolution

PR #87 squash-merged as `9a7e7224` from reviewed head `433f1f24f4d7cfb2d655db20f6e567c449f1a2c7`. CI passed on that head (the Swift job needed several re-runs because no macOS runner was available; it then ran and passed), and independent review approved it twice with no findings, before and after the rebase onto `main`. Per Eli's decision in map `074`, the plain `curl … | bash` install may fail on the missing `MacParakeet.dmg.sha256` until the first release after this merge publishes it. Not yet exercised at merge time: the signed-DMG job is skipped on pull requests, so bundling `install.sh` into a release build and the installer check in DMG verification first run on the release after merge.
