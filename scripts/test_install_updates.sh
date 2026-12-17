#!/bin/bash
# Tests install.sh's checks and its update modes (MACPARAKEET_UPDATE=stage|swap) against releases
# made here: stand-in apps of real Mach-O binaries, signed ad hoc, in real disk images, served from
# file:// URLs. Nothing outside a temporary folder is touched: no /Applications, no ~/Applications,
# no home, and the stand-ins carry a test bundle identifier. Each run's home is <root>/home, so the
# app goes in <root>/home/Applications, and <root>/Applications stands in for /Applications. Needs
# macOS (hdiutil, codesign). docs/distribution.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/install.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macparakeet-install-update-tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TEST_ID="com.macparakeet.install-test"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# fake_app <dir> <version> [bundle id]: a stand-in MacParakeet.app signed ad hoc.
fake_app() {
  local app="$1/MacParakeet.app" version="$2" bundle_id="${3:-$TEST_ID}"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp /bin/sleep "$app/Contents/MacOS/MacParakeet"
  cp /bin/echo "$app/Contents/MacOS/macparakeet-cli"
  codesign --remove-signature "$app/Contents/MacOS/MacParakeet" "$app/Contents/MacOS/macparakeet-cli"
  echo "resource" >"$app/Contents/Resources/resource.txt"
  cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MacParakeet</string>
<key>CFBundleIdentifier</key><string>$bundle_id</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
</dict></plist>
EOF
  codesign --sign - "$app/Contents/MacOS/macparakeet-cli"
  codesign --sign - "$app"
}

# make_dmg <stage> <release> <version>: <release>/download/v<version>/MacParakeet.dmg of <stage>,
# its .sha256, and <release>/api/latest.json naming it the latest. hdiutil create now and then
# fails with "Resource busy", so it's tried up to five times.
make_dmg() {
  local stage="$1" release="$2" version="$3" attempt
  local files="$release/download/v$version"
  mkdir -p "$files" "$release/api"
  for attempt in 1 2 3 4 5; do
    if hdiutil create -volname MacParakeet -srcfolder "$stage" -format UDZO -ov "$files/MacParakeet.dmg" >/dev/null 2>&1; then
      break
    fi
    ((attempt < 5)) || fail "hdiutil create failed for $version"
    sleep "$attempt"
  done
  (cd "$files" && shasum -a 256 MacParakeet.dmg >MacParakeet.dmg.sha256)
  printf '{"tag_name": "v%s", "assets": []}\n' "$version" >"$release/api/latest.json"
}

# make_release <version> [bundle id]: a release of a stand-in app, made once per version and id.
make_release() {
  local version="$1" bundle_id="${2:-$TEST_ID}"
  local dir="$WORK/release-$version-$bundle_id"
  if [[ -d "$dir" ]]; then
    echo "$dir"
    return
  fi
  mkdir -p "$dir/stage"
  fake_app "$dir/stage" "$version" "$bundle_id"
  ln -s /Applications "$dir/stage/Applications"
  make_dmg "$dir/stage" "$dir" "$version"
  echo "$dir"
}

# run_install <root> <release> [VAR=value...]: runs install.sh with its folders in <root>.
run_install() {
  local root="$1" release="$2"
  shift 2
  mkdir -p "$root/home" "$root/Applications"
  env -i HOME="$root/home" TMPDIR="$root" SHELL=/bin/zsh PATH="${TEST_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}" \
    MACPARAKEET_RELEASE_URL="file://$release/api/latest.json" \
    MACPARAKEET_DOWNLOAD_URL="file://$release/download" \
    MACPARAKEET_OLD_APPLICATIONS_DIR="$root/Applications" \
    MACPARAKEET_BUNDLE_ID="$TEST_ID" \
    "$@" /bin/bash "$SCRIPT" >"$root/out" 2>&1
}

# update <mode> <root> <release> <version>: stage or swap, as the app runs install.sh, with the
# download in <root>/stage.
update() {
  local mode="$1" root="$2" release="$3" version="$4"
  run_install "$root" "$release" MACPARAKEET_UPDATE="$mode" MACPARAKEET_VERSION="$version" \
    MACPARAKEET_STAGE_DIR="$root/stage"
}

app_version() { plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist"; }
said() { grep -Fq -- "$2" "$1/out" || fail "$3: install.sh didn't say \"$2\":"$'\n'"$(cat "$1/out")"; }
no_partial_left() { [[ -z "$(find "$1" -maxdepth 1 -name '.partial.*' 2>/dev/null)" ]] || fail "$2: left its partial folder"; }

passed=0
run() {
  "$1"
  passed=$((passed + 1))
  echo "PASS: $1"
}

it_installs_a_checked_release_and_links_the_cli() {
  local root="$WORK/install" release
  release="$(make_release 9.9.9)"
  run_install "$root" "$release" || fail "install failed: $(cat "$root/out")"
  local app="$root/home/Applications/MacParakeet.app"
  [[ "$(app_version "$app")" == 9.9.9 ]] || fail "not 9.9.9"
  [[ "$(readlink "$root/home/.local/bin/macparakeet-cli")" == "$app/Contents/MacOS/macparakeet-cli" ]] || fail "no CLI link"
  said "$root" "Installed MacParakeet 9.9.9 at $app." "install"

  mkdir -p "$root/home/Applications" && fake_app "$WORK/install-older" 9.9.8 && rm -rf "$app" && mv "$WORK/install-older/MacParakeet.app" "$app"
  run_install "$root" "$release" || fail "update failed: $(cat "$root/out")"
  [[ "$(app_version "$app")" == 9.9.9 ]] || fail "not updated"
  [[ ! -e "$app.old" && ! -e "$app.new" ]] || fail "left the swap behind"
  said "$root" "Updating MacParakeet from 9.9.8 to 9.9.9." "update"
}

it_installs_nothing_from_a_download_that_fails_its_checksum() {
  local root="$WORK/damaged" release="$WORK/damaged-release"
  ditto "$(make_release 9.9.9)" "$release"
  printf '%064d  MacParakeet.dmg\n' 0 >"$release/download/v9.9.9/MacParakeet.dmg.sha256"
  if run_install "$root" "$release"; then fail "a damaged download installed"; fi
  said "$root" "doesn't match its checksum" "damaged"
  [[ ! -e "$root/home/Applications/MacParakeet.app" && ! -e "$root/home/.local/bin/macparakeet-cli" ]] || fail "installed something"
}

it_refuses_an_app_that_isnt_validly_signed_or_isnt_this_release() {
  local root="$WORK/tampered" release="$WORK/tampered-release"
  mkdir -p "$release/stage"
  fake_app "$release/stage" 9.9.9
  echo tampered >>"$release/stage/MacParakeet.app/Contents/Resources/resource.txt"
  make_dmg "$release/stage" "$release" 9.9.9
  if run_install "$root" "$release"; then fail "a tampered app installed"; fi
  said "$root" "isn't a complete, validly signed MacParakeet 9.9.9" "tampered"
  [[ ! -e "$root/home/Applications/MacParakeet.app" ]] || fail "installed a tampered app"

  local root2="$WORK/other-id"
  if run_install "$root2" "$(make_release 9.9.9 com.example.other)"; then fail "another bundle identifier installed"; fi
  said "$root2" "isn't a complete, validly signed MacParakeet 9.9.9" "other bundle identifier"

  local root3="$WORK/wrong-version" release3="$WORK/wrong-version-release"
  ditto "$(make_release 9.9.8)" "$release3"
  mv "$release3/download/v9.9.8" "$release3/download/v9.9.9"
  if run_install "$root3" "$release3" MACPARAKEET_VERSION=9.9.9; then fail "another version installed"; fi
  said "$root3" "isn't a complete, validly signed MacParakeet 9.9.9" "wrong version"
}

it_sends_the_github_token_only_to_githubs_api() {
  local root="$WORK/token" release
  release="$(make_release 9.9.9)"
  mkdir -p "$root/bin"
  printf '#!/bin/sh\ntouch "%s/gh-ran"\necho token\n' "$root" >"$root/bin/gh"
  chmod +x "$root/bin/gh"
  TEST_PATH="$root/bin:/usr/bin:/bin:/usr/sbin:/sbin" run_install "$root" "$release" ||
    fail "install failed: $(cat "$root/out")"
  [[ ! -e "$root/gh-ran" ]] || fail "asked gh for a token for a file:// release URL"
}

it_stages_a_release_and_leaves_the_installed_app_alone() {
  local root="$WORK/stage" release="$WORK/stage-release"
  mkdir -p "$root/home/Applications" "$root/stage/9.9.7/MacParakeet.app" "$root/stage/.partial.left"
  fake_app "$root/home/Applications" 9.9.8
  ditto "$(make_release 9.9.9)" "$release"
  update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
  [[ "$(app_version "$root/stage/9.9.9/MacParakeet.app")" == 9.9.9 ]] || fail "staged nothing"
  [[ "$(app_version "$root/home/Applications/MacParakeet.app")" == 9.9.8 ]] || fail "touched the installed app"
  [[ ! -e "$root/stage/9.9.7" && ! -e "$root/stage/.partial.left" ]] || fail "kept an older or unfinished download"
  no_partial_left "$root/stage" "stage"
  [[ ! -e "$root/home/.local/bin/macparakeet-cli" ]] || fail "linked the CLI"
  said "$root" "Downloaded MacParakeet 9.9.9 to $root/stage/9.9.9." "stage"

  rm "$release/download/v9.9.9/MacParakeet.dmg"
  update stage "$root" "$release" 9.9.9 || fail "second stage failed: $(cat "$root/out")"
  said "$root" "MacParakeet 9.9.9 is downloaded already." "second stage"
}

it_stages_nothing_from_a_download_that_fails_its_checksum() {
  local root="$WORK/stage-damaged" release="$WORK/stage-damaged-release"
  ditto "$(make_release 9.9.9)" "$release"
  printf '%064d  MacParakeet.dmg\n' 0 >"$release/download/v9.9.9/MacParakeet.dmg.sha256"
  if update stage "$root" "$release" 9.9.9; then fail "a damaged download staged"; fi
  said "$root" "doesn't match its checksum" "stage damaged"
  [[ ! -e "$root/stage/9.9.9" ]] || fail "staged a damaged download"
  no_partial_left "$root/stage" "stage damaged"
}

it_swaps_a_staged_release_in_while_the_old_one_runs() {
  local root="$WORK/swap" release pid
  mkdir -p "$root/home/Applications"
  fake_app "$root/home/Applications" 9.9.8
  release="$(make_release 9.9.9)"
  update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
  # The old app running, as MacParakeet would be.
  "$root/home/Applications/MacParakeet.app/Contents/MacOS/MacParakeet" 60 &
  pid=$!
  update swap "$root" "$release" 9.9.9 || { kill "$pid"; fail "swap failed: $(cat "$root/out")"; }
  kill -0 "$pid" 2>/dev/null || fail "the running process stopped"
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  local app="$root/home/Applications/MacParakeet.app"
  [[ "$(app_version "$app")" == 9.9.9 ]] || fail "not swapped in"
  codesign --verify --deep --strict "$app" || fail "the swapped-in app isn't validly signed"
  [[ ! -e "$root/stage/9.9.9" ]] || fail "kept the download"
  [[ ! -e "$app.old" && ! -e "$app.new" ]] || fail "left the swap behind"
  [[ "$(readlink "$root/home/.local/bin/macparakeet-cli")" == "$app/Contents/MacOS/macparakeet-cli" ]] || fail "no CLI link"
  said "$root" "Installed MacParakeet 9.9.9 at $app." "swap"
}

it_swaps_only_a_validly_signed_download_of_that_version() {
  local root="$WORK/swap-checked" release
  mkdir -p "$root/home/Applications"
  fake_app "$root/home/Applications" 9.9.8
  release="$(make_release 9.9.9)"
  if update swap "$root" "$release" 9.9.9; then fail "swapped in nothing"; fi
  said "$root" "isn't a complete, validly signed MacParakeet 9.9.9; download it again." "missing"

  update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
  echo tampered >>"$root/stage/9.9.9/MacParakeet.app/Contents/Resources/resource.txt"
  if update swap "$root" "$release" 9.9.9; then fail "swapped in a tampered download"; fi
  [[ "$(app_version "$root/home/Applications/MacParakeet.app")" == 9.9.8 ]] || fail "replaced the installed app"
}

# An app running from /Applications updates into ~/Applications, created, removes the copy it ran
# from, links the CLI there, and keeps running until it restarts.
it_moves_an_app_running_from_applications_to_home_applications() {
  local root="$WORK/swap-move" release pid
  mkdir -p "$root/Applications"
  fake_app "$root/Applications" 9.9.8
  release="$(make_release 9.9.9)"
  update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
  [[ ! -e "$root/home/Applications" ]] || fail "stage made ~/Applications"
  "$root/Applications/MacParakeet.app/Contents/MacOS/MacParakeet" 60 &
  pid=$!
  update swap "$root" "$release" 9.9.9 || { kill "$pid"; fail "swap failed: $(cat "$root/out")"; }
  kill -0 "$pid" 2>/dev/null || fail "the running process stopped"
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  local app="$root/home/Applications/MacParakeet.app"
  [[ "$(app_version "$app")" == 9.9.9 ]] || fail "not swapped into ~/Applications"
  [[ ! -e "$root/Applications/MacParakeet.app" ]] || fail "kept the /Applications copy"
  [[ -z "$(ls -A "$root/Applications")" ]] || fail "left something behind in /Applications"
  [[ "$(readlink "$root/home/.local/bin/macparakeet-cli")" == "$app/Contents/MacOS/macparakeet-cli" ]] ||
    fail "the CLI link doesn't name the ~/Applications app"
  said "$root" "Installed MacParakeet 9.9.9 at $app." "move"
  said "$root" "Removed the older copy at $root/Applications/MacParakeet.app." "move"
}

# A managed Mac's /Applications isn't writable: the update still lands in ~/Applications without
# administrator rights, and leaves the copy there with a word.
it_updates_beside_an_applications_folder_it_cant_write() {
  local root="$WORK/swap-readonly" release
  mkdir -p "$root/Applications"
  fake_app "$root/Applications" 9.9.8
  release="$(make_release 9.9.9)"
  update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
  chmod a-w "$root/Applications"
  if ! update swap "$root" "$release" 9.9.9; then chmod u+w "$root/Applications"; fail "swap failed: $(cat "$root/out")"; fi
  chmod u+w "$root/Applications"
  local app="$root/home/Applications/MacParakeet.app"
  [[ "$(app_version "$app")" == 9.9.9 ]] || fail "not swapped into ~/Applications"
  [[ "$(app_version "$root/Applications/MacParakeet.app")" == 9.9.8 ]] || fail "changed the read-only copy"
  [[ "$(readlink "$root/home/.local/bin/macparakeet-cli")" == "$app/Contents/MacOS/macparakeet-cli" ]] ||
    fail "the CLI link doesn't name the ~/Applications app"
  said "$root" "Left the older copy at $root/Applications/MacParakeet.app in place: removing it needs administrator rights." "read-only"

  # A fresh install beside it lands in ~/Applications too.
  local fresh="$WORK/install-readonly"
  mkdir -p "$fresh/Applications"
  fake_app "$fresh/Applications" 9.9.8
  chmod a-w "$fresh/Applications"
  if ! run_install "$fresh" "$release"; then chmod u+w "$fresh/Applications"; fail "install failed: $(cat "$fresh/out")"; fi
  chmod u+w "$fresh/Applications"
  [[ "$(app_version "$fresh/home/Applications/MacParakeet.app")" == 9.9.9 ]] || fail "install not in ~/Applications"
  said "$fresh" "Left the older copy at $fresh/Applications/MacParakeet.app in place" "install read-only"
}

it_fails_a_swap_into_a_folder_it_cant_write() {
  local root="$WORK/swap-home-readonly" release
  mkdir -p "$root/home/Applications"
  fake_app "$root/home/Applications" 9.9.8
  release="$(make_release 9.9.9)"
  update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
  chmod a-w "$root/home/Applications"
  if update swap "$root" "$release" 9.9.9; then chmod u+w "$root/home/Applications"; fail "swapped into a folder it can't write"; fi
  chmod u+w "$root/home/Applications"
  said "$root" "Can't write to $root/home/Applications; set MACPARAKEET_APPLICATIONS_DIR to a folder you can." "read-only"
  [[ "$(app_version "$root/home/Applications/MacParakeet.app")" == 9.9.8 ]] || fail "replaced the installed app"
  [[ -d "$root/stage/9.9.9/MacParakeet.app" ]] || fail "lost the download"
}

# The install removes the /Applications copy MacParakeet runs from, and says to reopen it.
it_says_to_reopen_an_app_running_from_the_removed_copy() {
  local root="$WORK/install-running" release pid
  mkdir -p "$root/Applications"
  fake_app "$root/Applications" 9.9.8
  release="$(make_release 9.9.9)"
  "$root/Applications/MacParakeet.app/Contents/MacOS/MacParakeet" 60 &
  pid=$!
  run_install "$root" "$release" || { kill "$pid"; fail "install failed: $(cat "$root/out")"; }
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  [[ ! -e "$root/Applications/MacParakeet.app" ]] || fail "kept the /Applications copy"
  said "$root" "MacParakeet is still running from the removed $root/Applications/MacParakeet.app: quit it and open $root/home/Applications/MacParakeet.app." "running"
}

it_needs_a_version_and_a_folder_to_update() {
  local root="$WORK/update-args" release
  release="$(make_release 9.9.9)"
  if run_install "$root" "$release" MACPARAKEET_UPDATE=stage; then fail "staged without a version"; fi
  said "$root" "MACPARAKEET_UPDATE=stage needs MACPARAKEET_VERSION and MACPARAKEET_STAGE_DIR." "no version"
  if run_install "$root" "$release" MACPARAKEET_UPDATE=bogus; then fail "ran an unknown mode"; fi
  said "$root" 'MACPARAKEET_UPDATE is "bogus": stage, swap, or unset.' "unknown mode"
}

run it_installs_a_checked_release_and_links_the_cli
run it_installs_nothing_from_a_download_that_fails_its_checksum
run it_refuses_an_app_that_isnt_validly_signed_or_isnt_this_release
run it_sends_the_github_token_only_to_githubs_api
run it_stages_a_release_and_leaves_the_installed_app_alone
run it_stages_nothing_from_a_download_that_fails_its_checksum
run it_swaps_a_staged_release_in_while_the_old_one_runs
run it_swaps_only_a_validly_signed_download_of_that_version
run it_moves_an_app_running_from_applications_to_home_applications
run it_updates_beside_an_applications_folder_it_cant_write
run it_fails_a_swap_into_a_folder_it_cant_write
run it_says_to_reopen_an_app_running_from_the_removed_copy
run it_needs_a_version_and_a_folder_to_update
echo "All $passed installer update tests passed."
