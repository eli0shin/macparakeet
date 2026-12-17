# Distribution

GitHub Releases on `eli0shin/macparakeet` is MacParakeet's only publication target. There is no
Sparkle, appcast, or Homebrew cask. Installed releases update themselves from the same releases,
with the `install.sh` they carry. Horde and the AeroSpace fork use the same flow.

## Releases

After CI passes on `main`, **Publish GitHub Release** (`.github/workflows/release.yml`) plans the
next `vX.Y.Z` tag (`scripts/ci/plan_github_release.py`) and builds the app through
`scripts/ci/publish_signed_artifact.sh` with `SIGNED_ARTIFACT_RELEASE=1`. That build is Developer
ID signed, notarized and verified (`scripts/ci/verify_signed_dmg.sh`). The workflow then creates the
release with two assets:

- `MacParakeet.dmg`: the app, with an Applications shortcut;
- `MacParakeet.dmg.sha256`: its SHA-256, in `shasum -a 256` format.

When GitHub cancels a CI or release job without ever giving it a runner, **Re-run Unacquired
Jobs** (`.github/workflows/rerun-unacquired.yml`) re-runs it, at most twice per run. A CI re-run
that passes on `main` leads to the release as a first-attempt pass does (`scripts/ci/README.md`
"Jobs GitHub never started").

Only a release build carries `Contents/Resources/install.sh` (`BUNDLE_INSTALLER=1` in
`scripts/dist/build_app_bundle.sh`). `verify_signed_dmg.sh` checks that the release app carries this
commit's `install.sh`, and that any other signed build (the manually dispatched development DMG in
`ci.yml`) carries none.

## `install.sh`

```bash
curl -fsSL https://raw.githubusercontent.com/eli0shin/macparakeet/main/install.sh | bash
```

The repository-root `install.sh`:

1. Fails clearly on anything but Apple Silicon macOS.
2. Reads the latest release's tag from GitHub's `releases/latest` API (`plutil` parses the JSON).
   When the GitHub CLI is installed and logged in, the request carries its token ([The
   token](#the-token)).
3. Leaves an installed `~/Applications/MacParakeet.app` of the same or a newer version alone.
   Versions compare numerically.
4. Otherwise downloads `MacParakeet.dmg` and `MacParakeet.dmg.sha256` from
   `releases/download/v<version>/` and checks the SHA-256. A mismatch stops it before anything is
   mounted or installed.
5. Mounts the image read-only and checks that the app inside is this release: both executables are
   present, the bundle identifier is `com.macparakeet.MacParakeet`, `CFBundleShortVersionString` is
   the version, and `codesign --verify --deep --strict` passes. Then it copies the app out.
6. Moves it into `~/Applications`, making that folder when it's missing, beside the installed app,
   then swaps the two with two renames, so a running MacParakeet keeps running on the version it
   started with. It checks the signature again afterwards. No step needs `sudo` or administrator
   rights, so it works on a managed Mac whose `/Applications` isn't writable.
7. Removes `/Applications/MacParakeet.app`, where earlier releases installed and where the DMG's
   drag puts it, when there is one and that needs no administrator rights. It's renamed aside, then
   deleted, so a removal stopped partway leaves no broken `MacParakeet.app`. When it can't, it
   leaves the copy in place, says so on stderr and carries on. When MacParakeet is running from the
   copy it removed, it says to quit it and open the `~/Applications` app.
8. Links `~/.local/bin/macparakeet-cli` to the bundled CLI and adds `~/.local/bin` to the zsh or
   bash profile's `PATH` once.

It never launches the app. `MACPARAKEET_VERSION` installs a given version.
`MACPARAKEET_RELEASE_URL`, `MACPARAKEET_DOWNLOAD_URL` and `MACPARAKEET_APPLICATIONS_DIR` (the
app's folder, `~/Applications`) point it elsewhere, `file://` URLs included.
`MACPARAKEET_OLD_APPLICATIONS_DIR` names the folder whose copy it removes (`/Applications`), and
`MACPARAKEET_BUNDLE_ID` exists for the tests.
`scripts/test_install.sh` tests the install path with stand-in tools on any OS. On macOS,
`scripts/test_install_updates.sh` tests the checks and the update modes against releases it builds
from real, ad-hoc-signed stand-in apps in real disk images, served from `file://` URLs. Both give
the script a temporary home and a stand-in for `/Applications`, one that isn't writable included,
and never touch `/Applications`, `~/Applications` or the home folder.

## Updates

The app and its CLI update with the `install.sh` that the release carries. They read the script
first, since a swap replaces the app it's in, and run it with `MACPARAKEET_UPDATE` set to one of two
modes:

- `stage` downloads `MACPARAKEET_VERSION` and checks it exactly as an install does (checksum, bundle
  identifier, version, signature). It saves it to
  `~/Library/Application Support/MacParakeet/update/<version>/MacParakeet.app`
  (`MACPARAKEET_STAGE_DIR`) and leaves the installed app alone. It downloads into a hidden partial
  folder first and renames that into place. It removes older and unfinished downloads.
- `swap` checks the staged app's signature and version again and swaps it in for
  `~/Applications/MacParakeet.app` as an install does. It then removes the staged folder. Like an
  install, it removes an `/Applications` copy where it may and links
  `~/.local/bin/macparakeet-cli` to the new app. It never needs administrator rights. The line about
  a copy it had to leave, or a CLI link it couldn't make, goes to stderr, which
  `macparakeet-cli update` prints.

**Which builds update.** Only an installed release does: a release build whose version is a plain
`x.y.z` (not `0.0.0`), running from a `MacParakeet.app` that carries `install.sh`. The following
never check for updates, and `macparakeet-cli update` says why:

- debug builds (`swift run`, `swift test`, Xcode);
- `scripts/dev/run_app.sh`'s `MacParakeet-Dev.app`;
- local `scripts/dist/build_app_bundle.sh` bundles (`0.0.0`, no `install.sh`);
- the development CI DMG (it has no `install.sh`).

Updates always go to `~/Applications/MacParakeet.app`, wherever the running copy is. An app
running from `/Applications` updates into `~/Applications`, removes the copy it ran from when it
may, and restarts from `~/Applications`. 0.7.55, the first release that updates itself, predates
this and updates with the `install.sh` it carries: its next update still goes to `/Applications`
(where that isn't writable, it fails and says to run the installer), and the update after that
moves it.

**Checks.** The app checks `releases/latest` at launch, then every hour. It looks at the clock every
30 s and also checks at the first look after the Mac wakes: the clock that stops during sleep has
fallen behind the one that doesn't. A check whose request never left the Mac (no network, no DNS,
nothing answered) is tried again at each look, so it runs as soon as the network is back. It's
logged once and shows nothing. Background failures only go to the unified log (subsystem
`com.macparakeet`, category `Updates`). `MACPARAKEET_RELEASE_URL` points the check elsewhere.

**Downloads.** When the latest release is newer than the running version and both its assets are
up, the app stages it in the background without asking. Once the download is checked, the menu
bar menu says **MacParakeet <version> is ready** above **Restart to update**. A download staged by an
earlier run, or by the CLI, is ready at the next launch.

**Restart to update** first checks for the latest release, since a newer one may have come out
after the download that's ready. While it does, the menu says "Checking for updates…", and then
"Downloading MacParakeet <version>…" if there's a newer release to download. When the check fails,
the newer release's assets aren't up yet, or its download fails, it installs the download that's
ready instead. Then it swaps the version in and quits through the app's normal Quit path. An active
meeting recording still gets its quit prompt, and ending and transcribing it finishes before the
quit. As the app terminates, a small shell waits for this process to end, then opens
`~/Applications/MacParakeet.app` with `open`, also for an app that ran from `/Applications`. If the
user cancels the quit, nothing restarts. The menu then says **MacParakeet <version> is installed**
and keeps **Restart to update**, which restarts on the installed version without downloading it
again. A failure shows in the menu as "Can't update: <why>".

MacParakeet never restarts on its own; it restarts only when the user asks.

**`macparakeet-cli update`** works the same way from the command line. It checks, downloads unless a
download is ready already, and swaps. When it's already current, it prints
`MacParakeet <version> is up to date.` After a swap, it posts the
`com.macparakeet.MacParakeet.restartToUpdate` distributed notification. A running installed release
restarts through its own Restart to update path, but only when the app on disk is a newer release
than the one it runs. The CLI waits up to 60 s for the app to quit. If it doesn't quit in that time
(it may be asking about a meeting), the CLI says the app restarts once it quits, or to quit and
reopen it. The CLI prints progress and install notes to stderr and the result to stdout. On any
failure, including a build that doesn't update, it prints `Can't update: <why>` and exits 1.

### The token

GitHub's API allows 60 requests an hour from an address without a token. The app's checks, the
CLI's and `install.sh` use the GitHub CLI's token when they can: `gh auth token --hostname
github.com`, given 5 s, looked for on `PATH` and in the usual Homebrew, mise, Nix and `~/.local/bin`
places, since an app started at login has launchd's `PATH`. Only `https://api.github.com/` gets the
token, never a `MACPARAKEET_RELEASE_URL` elsewhere, and downloads go without it. The token never
appears in a process's arguments, a log or on disk. When `gh` is missing, logged out, or slow, the
request goes unauthenticated without saying so. A token GitHub refuses is dropped and the request
made once more without it.
