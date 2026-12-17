#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/macparakeet-install-tests.XXXXXX")"
trap 'rm -rf "$TEST_ROOT"' EXIT

pass_count=0
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
pass() {
  pass_count=$((pass_count + 1))
  echo "PASS: $*"
}
assert_contains() {
  [[ "$1" == *"$2"* ]] || fail "expected output to contain: $2"
}
assert_file_contains_once() {
  local count
  count="$(grep -Fxc "$2" "$1" || true)"
  [[ "$count" == "1" ]] || fail "expected one '$2' entry in $1, found $count"
}

EXPECTED_PATH_LINE="export PATH=\"\$HOME/.local/bin:\$PATH\""

make_mocks() {
  local directory="$1"
  mkdir -p "$directory"

  cat >"$directory/uname" <<'MOCK'
#!/bin/bash
if [[ "$1" == "-s" ]]; then
  echo "${TEST_OS:-Darwin}"
else
  echo "${TEST_ARCH:-arm64}"
fi
MOCK

  cat >"$directory/curl" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"$TEST_LOG/curl"
url=""
output=""
while (($#)); do
  case "$1" in
    -o) output="$2"; shift ;;
    -H) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
[[ -n "$output" ]] || exit 1
case "$url" in
  */releases/latest) printf '{"tag_name": "v%s"}\n' "$TEST_LATEST_VERSION" >"$output" ;;
  */download/v"$TEST_LATEST_VERSION"/MacParakeet.dmg) printf 'dmg' >"$output" ;;
  */download/v"$TEST_LATEST_VERSION"/MacParakeet.dmg.sha256)
    printf '%s  MacParakeet.dmg\n' "$(printf 'dmg' | shasum -a 256 | awk '{ print $1 }')" >"$output"
    ;;
  *) exit 22 ;;
esac
MOCK

  cat >"$directory/plutil" <<'MOCK'
#!/bin/bash
key="$2"
file="${!#}"
case "$file" in
  *.json) sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' "$file" ;;
  *)
    case "$key" in
      CFBundleShortVersionString) cat "$(dirname "$file")/Info.test-version" ;;
      CFBundleIdentifier) echo com.macparakeet.MacParakeet ;;
      *) exit 1 ;;
    esac
    ;;
esac
MOCK

  cat >"$directory/codesign" <<'MOCK'
#!/bin/bash
exit 0
MOCK

  cat >"$directory/hdiutil" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"$TEST_LOG/hdiutil"
if [[ "$1" == "attach" ]]; then
  while (($#)); do
    if [[ "$1" == "-mountpoint" ]]; then
      mount_point="$2"
      break
    fi
    shift
  done
  app="$mount_point/MacParakeet.app"
  mkdir -p "$app/Contents/MacOS"
  printf '%s\n' "$TEST_LATEST_VERSION" >"$app/Contents/Info.test-version"
  printf '#!/bin/bash\n' >"$app/Contents/MacOS/macparakeet-cli"
  printf '#!/bin/bash\n' >"$app/Contents/MacOS/MacParakeet"
  chmod +x "$app/Contents/MacOS/macparakeet-cli" "$app/Contents/MacOS/MacParakeet"
fi
MOCK

  cat >"$directory/ditto" <<'MOCK'
#!/bin/bash
cp -R "$1" "$2"
MOCK

  chmod +x "$directory"/*
}

new_case() {
  CASE_DIR="$(mktemp -d "$TEST_ROOT/case.XXXXXX")"
  HOME_DIR="$CASE_DIR/home"
  # install.sh's default, ~/Applications, which the install creates. OLD_APPLICATIONS_DIR stands in
  # for /Applications, so no test touches the real one.
  APPLICATIONS_DIR="$HOME_DIR/Applications"
  OLD_APPLICATIONS_DIR="$CASE_DIR/Applications"
  MOCK_DIR="$CASE_DIR/mocks"
  TEST_LOG="$CASE_DIR/log"
  mkdir -p "$HOME_DIR" "$OLD_APPLICATIONS_DIR" "$TEST_LOG"
  make_mocks "$MOCK_DIR"
}

# seed_install <version> [marker] [applications dir]
seed_install() {
  local version="$1" marker="${2:-}"
  local app="${3:-$APPLICATIONS_DIR}/MacParakeet.app"
  mkdir -p "$app/Contents/MacOS"
  printf '%s\n' "$version" >"$app/Contents/Info.test-version"
  printf '#!/bin/bash\n' >"$app/Contents/MacOS/macparakeet-cli"
  chmod +x "$app/Contents/MacOS/macparakeet-cli"
  if [[ -n "$marker" ]]; then
    printf '%s\n' "$marker" >"$app/$marker"
  fi
}

run_installer() {
  env \
    HOME="$HOME_DIR" \
    SHELL="${TEST_SHELL:-/bin/zsh}" \
    PATH="$MOCK_DIR:/usr/bin:/bin" \
    TEST_LOG="$TEST_LOG" \
    TEST_LATEST_VERSION="$TEST_LATEST_VERSION" \
    TEST_OS="${TEST_OS:-Darwin}" \
    TEST_ARCH="${TEST_ARCH:-arm64}" \
    MACPARAKEET_OLD_APPLICATIONS_DIR="$OLD_APPLICATIONS_DIR" \
    /bin/bash "$ROOT/install.sh" 2>&1
}

new_case
TEST_LATEST_VERSION="1.2.3"
output="$(run_installer)"
[[ "$(cat "$APPLICATIONS_DIR/MacParakeet.app/Contents/Info.test-version")" == "1.2.3" ]] || fail "absent app was not installed"
[[ "$(readlink "$HOME_DIR/.local/bin/macparakeet-cli")" == "$APPLICATIONS_DIR/MacParakeet.app/Contents/MacOS/macparakeet-cli" ]] || fail "CLI symlink has the wrong target"
assert_contains "$output" "MacParakeet is not installed"
pass "absent installation lands in ~/Applications, created, with the CLI symlink"

new_case
TEST_LATEST_VERSION="2.0.0"
seed_install "1.9.9" "old-install" "$OLD_APPLICATIONS_DIR"
output="$(run_installer)"
[[ "$(cat "$APPLICATIONS_DIR/MacParakeet.app/Contents/Info.test-version")" == "2.0.0" ]] || fail "not installed in ~/Applications"
[[ ! -e "$OLD_APPLICATIONS_DIR/MacParakeet.app" ]] || fail "the /Applications copy was not removed"
[[ -z "$(ls -A "$OLD_APPLICATIONS_DIR")" ]] || fail "left something behind in /Applications"
[[ "$(readlink "$HOME_DIR/.local/bin/macparakeet-cli")" == "$APPLICATIONS_DIR/MacParakeet.app/Contents/MacOS/macparakeet-cli" ]] || fail "CLI symlink has the wrong target"
assert_contains "$output" "Removed the older copy at $OLD_APPLICATIONS_DIR/MacParakeet.app."
pass "an /Applications install moves to ~/Applications"

new_case
TEST_LATEST_VERSION="2.0.0"
seed_install "1.9.9" "old-install" "$OLD_APPLICATIONS_DIR"
chmod a-w "$OLD_APPLICATIONS_DIR"
output="$(run_installer)" || { chmod u+w "$OLD_APPLICATIONS_DIR"; fail "install failed beside a read-only /Applications: $output"; }
chmod u+w "$OLD_APPLICATIONS_DIR"
[[ "$(cat "$APPLICATIONS_DIR/MacParakeet.app/Contents/Info.test-version")" == "2.0.0" ]] || fail "not installed in ~/Applications"
[[ -e "$OLD_APPLICATIONS_DIR/MacParakeet.app/old-install" ]] || fail "the read-only /Applications copy changed"
assert_contains "$output" "Left the older copy at $OLD_APPLICATIONS_DIR/MacParakeet.app in place: removing it needs administrator rights."
pass "a read-only /Applications copy is left in place, with a message"

new_case
TEST_LATEST_VERSION="2.0.0"
seed_install "1.9.9" "old-install"
output="$(run_installer)"
[[ ! -e "$APPLICATIONS_DIR/MacParakeet.app/old-install" ]] || fail "older app was not replaced"
assert_contains "$output" "Updating MacParakeet from 1.9.9 to 2.0.0"
pass "older installation update"

new_case
TEST_LATEST_VERSION="1.10.0"
seed_install "1.9.9" "old-install"
run_installer >/dev/null
[[ ! -e "$APPLICATIONS_DIR/MacParakeet.app/old-install" ]] || fail "numeric dotted update was compared lexically"
pass "dotted versions are compared numerically"

for installed in 1.10.0 2.0.0; do
  new_case
  TEST_LATEST_VERSION="1.10.0"
  seed_install "$installed" "preserve-me"
  output="$(run_installer)"
  [[ -e "$APPLICATIONS_DIR/MacParakeet.app/preserve-me" ]] || fail "$installed installation was replaced"
  assert_contains "$output" "is current or newer; skipping app installation"
done
pass "equal and newer installations are skipped"

new_case
TEST_LATEST_VERSION="3.0.0"
TEST_SHELL="/bin/zsh"
seed_install "3.0.0"
mkdir -p "$HOME_DIR/.local/bin"
ln -s /wrong/target "$HOME_DIR/.local/bin/macparakeet-cli"
printf '# %s\n' "$EXPECTED_PATH_LINE" >"$HOME_DIR/.zprofile"
run_installer >/dev/null
run_installer >/dev/null
assert_file_contains_once "$HOME_DIR/.zprofile" "$EXPECTED_PATH_LINE"
[[ "$(readlink "$HOME_DIR/.local/bin/macparakeet-cli")" == "$APPLICATIONS_DIR/MacParakeet.app/Contents/MacOS/macparakeet-cli" ]] || fail "existing CLI symlink was not repaired"
[[ ! -f "$TEST_LOG/hdiutil" ]] || fail "repeated current install mounted a DMG"
pass "repeated zsh setup is idempotent and repairs the CLI symlink"

equivalent_path_lines=(
  "export PATH=\"\$HOME/.local/bin:\${PATH}\""
  "export PATH=\"\${HOME}/.local/bin:\$PATH\""
  "export PATH=\"\${HOME}/.local/bin:\${PATH}\""
)
for path_line in "${equivalent_path_lines[@]}"; do
  new_case
  TEST_LATEST_VERSION="3.0.0"
  TEST_SHELL="/bin/zsh"
  seed_install "3.0.0"
  printf '%s\n' "$path_line" >"$HOME_DIR/.zprofile"
  run_installer >/dev/null
  run_installer >/dev/null
  [[ "$(cat "$HOME_DIR/.zprofile")" == "$path_line" ]] || fail "equivalent PATH entry was duplicated: $path_line"
done
pass "equivalent HOME and PATH forms remain idempotent"

new_case
TEST_LATEST_VERSION="3.0.0"
TEST_SHELL="/bin/bash"
seed_install "3.0.0"
run_installer >/dev/null
run_installer >/dev/null
assert_file_contains_once "$HOME_DIR/.bash_profile" "$EXPECTED_PATH_LINE"
pass "bash PATH setup is idempotent"

new_case
TEST_LATEST_VERSION="3.0.0"
TEST_SHELL="/bin/bash"
seed_install "3.0.0"
printf 'export EXISTING_SETTING=kept\n' >"$HOME_DIR/.profile"
run_installer >/dev/null
[[ ! -e "$HOME_DIR/.bash_profile" ]] || fail "installer masked an existing Bash profile"
assert_file_contains_once "$HOME_DIR/.profile" "$EXPECTED_PATH_LINE"
pass "bash setup preserves the existing login profile"

new_case
TEST_LATEST_VERSION="3.0.0"
TEST_SHELL="/bin/zsh"
seed_install "3.0.0"
mkdir -p "$HOME_DIR/.local/bin"
printf 'keep me\n' >"$HOME_DIR/.local/bin/macparakeet-cli"
if run_installer >/dev/null; then
  fail "installer replaced a non-symlink CLI file"
fi
[[ "$(cat "$HOME_DIR/.local/bin/macparakeet-cli")" == "keep me" ]] || fail "non-symlink CLI file changed"
pass "non-symlink CLI file is preserved"

for platform in "Linux arm64" "Darwin x86_64"; do
  new_case
  TEST_LATEST_VERSION="3.0.0"
  TEST_OS="${platform% *}"
  TEST_ARCH="${platform#* }"
  if output="$(run_installer)"; then
    fail "unsupported system $platform succeeded"
  fi
  assert_contains "$output" "requires Apple Silicon macOS"
done
pass "unsupported systems fail clearly"

echo "All $pass_count installer tests passed."
