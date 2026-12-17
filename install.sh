#!/bin/bash
# Installs or updates MacParakeet (eli0shin/macparakeet) from its latest GitHub Release:
#
#   curl -fsSL https://raw.githubusercontent.com/eli0shin/macparakeet/main/install.sh | bash
#
# The app goes in ~/Applications and the CLI is linked in ~/.local/bin; no step needs
# administrator rights. A copy in /Applications, where earlier installs and the DMG put it, is removed
# when that needs no administrator rights. docs/distribution.md.
#
# Release builds carry this script in Contents/Resources and run it for their own updates, with
# MACPARAKEET_UPDATE set: `stage` downloads and checks MACPARAKEET_VERSION into
# MACPARAKEET_STAGE_DIR/<version>, leaving the installed app alone, and `swap` checks that download
# again and swaps it in, wherever the running copy is. docs/distribution.md "Updates".
set -euo pipefail

REPO="eli0shin/macparakeet"
RELEASE_URL="${MACPARAKEET_RELEASE_URL:-https://api.github.com/repos/${REPO}/releases/latest}"
DOWNLOAD_URL="${MACPARAKEET_DOWNLOAD_URL:-https://github.com/${REPO}/releases/download}"
BUNDLE_ID="${MACPARAKEET_BUNDLE_ID:-com.macparakeet.MacParakeet}"
MODE="${MACPARAKEET_UPDATE:-install}"
STAGE_DIR="${MACPARAKEET_STAGE_DIR:-}"
APPLICATIONS_DIR="${MACPARAKEET_APPLICATIONS_DIR:-${HOME}/Applications}"
OLD_APPLICATIONS_DIR="${MACPARAKEET_OLD_APPLICATIONS_DIR:-/Applications}"
APP_PATH="${APPLICATIONS_DIR}/MacParakeet.app"
CLI_PATH="${APP_PATH}/Contents/MacOS/macparakeet-cli"
BIN_DIR="${HOME}/.local/bin"
CLI_LINK="${BIN_DIR}/macparakeet-cli"
DMG_NAME="MacParakeet.dmg"
VERSION_PATTERN='^[0-9]+(\.[0-9]+)*$'

fail() {
  echo "$*" >&2
  exit 1
}

case "$MODE" in
  install) ;;
  stage | swap)
    [[ -n "${MACPARAKEET_VERSION:-}" && -n "$STAGE_DIR" ]] ||
      fail "MACPARAKEET_UPDATE=${MODE} needs MACPARAKEET_VERSION and MACPARAKEET_STAGE_DIR."
    ;;
  *) fail "MACPARAKEET_UPDATE is \"${MODE}\": stage, swap, or unset." ;;
esac

OS="$(uname -s)"
ARCH="$(uname -m)"
if [[ "$OS" != "Darwin" || "$ARCH" != "arm64" ]]; then
  fail "Unsupported system: MacParakeet requires Apple Silicon macOS (found ${OS} ${ARCH})."
fi

TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/macparakeet-install.XXXXXX")"
MOUNT_DIR="${TEMP_DIR}/mount"
MOUNTED=0
PARTIAL_DIR=""
cleanup() {
  if ((MOUNTED)); then
    hdiutil detach "$MOUNT_DIR" -quiet -force 2>/dev/null || true
  fi
  rm -rf "$TEMP_DIR"
  if [[ -n "$PARTIAL_DIR" ]]; then
    rm -rf "$PARTIAL_DIR"
  fi
}
trap cleanup EXIT

version_greater_than() {
  local left="${1#v}" right="${2#v}" index left_part right_part
  local -a left_parts right_parts

  [[ "$left" =~ $VERSION_PATTERN && "$right" =~ $VERSION_PATTERN ]] || return 2
  IFS=. read -r -a left_parts <<<"$left"
  IFS=. read -r -a right_parts <<<"$right"

  for ((index = 0; index < ${#left_parts[@]} || index < ${#right_parts[@]}; index++)); do
    left_part="${left_parts[index]:-0}"
    right_part="${right_parts[index]:-0}"
    if ((10#$left_part > 10#$right_part)); then
      return 0
    fi
    if ((10#$left_part < 10#$right_part)); then
      return 1
    fi
  done
  return 1
}

# The GitHub CLI's token, when gh is installed and logged in, for GitHub's API only. It goes to no
# process's arguments and nowhere on disk.
github_token() {
  [[ "$RELEASE_URL" == https://api.github.com/* ]] || return 0
  command -v gh >/dev/null 2>&1 || return 0
  local token
  token="$(GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 gh auth token --hostname github.com 2>/dev/null)" ||
    return 0
  if [[ "$token" =~ ^[[:graph:]]+$ ]]; then
    printf '%s\n' "$token"
  fi
}

# GitHub allows 60 API requests an hour without a token. A token GitHub refuses (curl exits 22) is
# dropped and the request made again without it.
read_release() {
  local token status=0
  token="$(github_token)"
  if [[ -n "$token" ]]; then
    printf 'Authorization: Bearer %s\n' "$token" |
      curl -fsSL -H 'Accept: application/vnd.github+json' -H @- "$RELEASE_URL" -o "${TEMP_DIR}/release.json" ||
      status=$?
    [[ "$status" == 22 ]] || return "$status"
  fi
  curl -fsSL -H 'Accept: application/vnd.github+json' "$RELEASE_URL" -o "${TEMP_DIR}/release.json"
}

info_value() {
  plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null
}

# This release's MacParakeet, whole and validly signed.
is_version() {
  [[ -x "$1/Contents/MacOS/MacParakeet" && -x "$1/Contents/MacOS/macparakeet-cli" ]] || return 1
  [[ "$(info_value "$1" CFBundleIdentifier)" == "$BUNDLE_ID" ]] || return 1
  [[ "$(info_value "$1" CFBundleShortVersionString)" == "$VERSION" ]] || return 1
  codesign --verify --deep --strict "$1" 2>/dev/null
}

# download <destination>: downloads the release's DMG and its checksum, checks both, and copies
# the checked app out to <destination>.
download() {
  local base="${DOWNLOAD_URL}/v${VERSION}" want have
  echo "Downloading MacParakeet ${VERSION}."
  curl -fsSL "${base}/${DMG_NAME}" -o "${TEMP_DIR}/${DMG_NAME}" ||
    fail "Could not download ${DMG_NAME} from ${base} (a new release's build takes a while; try again later)."
  curl -fsSL "${base}/${DMG_NAME}.sha256" -o "${TEMP_DIR}/${DMG_NAME}.sha256" ||
    fail "Could not download ${DMG_NAME}.sha256 from ${base}."

  want="$(awk 'NR == 1 { print $1 }' "${TEMP_DIR}/${DMG_NAME}.sha256")"
  [[ "$want" =~ ^[0-9a-f]{64}$ ]] || fail "${DMG_NAME}.sha256 holds no SHA-256."
  have="$(shasum -a 256 "${TEMP_DIR}/${DMG_NAME}" | awk '{ print $1 }')"
  [[ "$have" == "$want" ]] ||
    fail "${DMG_NAME} doesn't match its checksum (got ${have}, expected ${want}): the download is damaged; nothing was installed."

  mkdir -p "$MOUNT_DIR"
  hdiutil attach "${TEMP_DIR}/${DMG_NAME}" -nobrowse -readonly -noautoopen -mountpoint "$MOUNT_DIR" -quiet ||
    fail "Could not open ${DMG_NAME}."
  MOUNTED=1
  [[ -d "${MOUNT_DIR}/MacParakeet.app" ]] || fail "The release disk image does not contain MacParakeet.app."
  is_version "${MOUNT_DIR}/MacParakeet.app" ||
    fail "MacParakeet.app in ${DMG_NAME} isn't a complete, validly signed MacParakeet ${VERSION}."
  ditto "${MOUNT_DIR}/MacParakeet.app" "$1" || fail "Could not copy MacParakeet.app out of ${DMG_NAME}."
  if hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null; then
    MOUNTED=0
  fi
}

# replace_app <app>: moves the checked <app> in beside the installed one, then two renames, so a
# running MacParakeet keeps running on the version it started with until it restarts.
replace_app() {
  mkdir -p "$APPLICATIONS_DIR" || fail "Could not create ${APPLICATIONS_DIR}."
  [[ -w "$APPLICATIONS_DIR" ]] ||
    fail "Can't write to ${APPLICATIONS_DIR}; set MACPARAKEET_APPLICATIONS_DIR to a folder you can."
  rm -rf "${APP_PATH}.new" "${APP_PATH}.old"
  mv "$1" "${APP_PATH}.new" || fail "Could not move MacParakeet.app into ${APPLICATIONS_DIR}."
  if [[ -e "$APP_PATH" ]]; then
    mv "$APP_PATH" "${APP_PATH}.old"
  fi
  mv "${APP_PATH}.new" "$APP_PATH"
  rm -rf "${APP_PATH}.old"
  codesign --verify --deep --strict "$APP_PATH" 2>/dev/null ||
    fail "${APP_PATH} isn't validly signed after the move."
  echo "Installed MacParakeet ${VERSION} at ${APP_PATH}."
}

# remove_old_app: removes the copy in /Applications, when there is one and that needs no
# administrator rights. It's renamed aside first, so a removal stopped partway leaves no broken
# MacParakeet.app. A copy it can't remove is left in place, with a line on stderr saying so.
OLD_APP_PATH="${OLD_APPLICATIONS_DIR}/MacParakeet.app"
MOVED_OUT=0
remove_old_app() {
  local aside="${OLD_APPLICATIONS_DIR}/.MacParakeet.app.removing.$$"
  [[ -e "$OLD_APP_PATH" ]] || return 0
  [[ "$(cd "$OLD_APPLICATIONS_DIR" && pwd -P)" != "$(cd "$APPLICATIONS_DIR" && pwd -P)" ]] || return 0
  if ! mv "$OLD_APP_PATH" "$aside" 2>/dev/null; then
    echo "Left the older copy at ${OLD_APP_PATH} in place: removing it needs administrator rights. Remove it yourself, and open MacParakeet from ${APP_PATH} from now on." >&2
    return 0
  fi
  MOVED_OUT=1
  if rm -rf "$aside" 2>/dev/null; then
    echo "Removed the older copy at ${OLD_APP_PATH}."
  else
    echo "Removing the older copy at ${OLD_APP_PATH} needs administrator rights for some of it; remove what's left at ${aside} yourself." >&2
  fi
}

# link_cli: links ~/.local/bin/macparakeet-cli to the installed app's CLI. A file there that isn't a
# link is left alone.
link_cli() {
  if [[ -e "$CLI_LINK" && ! -L "$CLI_LINK" ]]; then
    echo "Cannot configure the CLI: ${CLI_LINK} exists and is not a symlink." >&2
    return 1
  fi
  if ! mkdir -p "$BIN_DIR" || ! ln -sfn "$CLI_PATH" "$CLI_LINK"; then
    echo "Could not link ${CLI_LINK} to ${CLI_PATH}." >&2
    return 1
  fi
  echo "Configured ${CLI_LINK} -> ${CLI_PATH}."
}

VERSION="${MACPARAKEET_VERSION:-}"
if [[ -z "$VERSION" ]]; then
  read_release || fail "Could not read the latest MacParakeet release from ${RELEASE_URL}."
  TAG="$(plutil -extract tag_name raw -o - "${TEMP_DIR}/release.json" 2>/dev/null)" || TAG=""
  VERSION="${TAG#v}"
  [[ "$VERSION" =~ $VERSION_PATTERN ]] || fail "Could not resolve the latest MacParakeet release version."
fi
VERSION="${VERSION#v}"
[[ "$VERSION" =~ $VERSION_PATTERN ]] || fail "\"${VERSION}\" isn't a MacParakeet release version."

case "$MODE" in
  stage)
    STAGED="${STAGE_DIR}/${VERSION}"
    if is_version "${STAGED}/MacParakeet.app"; then
      echo "MacParakeet ${VERSION} is downloaded already."
    else
      mkdir -p "$STAGE_DIR" || fail "Could not create ${STAGE_DIR}."
      PARTIAL_DIR="$(mktemp -d "${STAGE_DIR}/.partial.XXXXXX")" || fail "Could not create a folder in ${STAGE_DIR}."
      download "${PARTIAL_DIR}/MacParakeet.app"
      rm -rf "$STAGED"
      mv "$PARTIAL_DIR" "$STAGED" || fail "Could not move the download into ${STAGED}."
      PARTIAL_DIR=""
      echo "Downloaded MacParakeet ${VERSION} to ${STAGED}."
    fi
    # Only one download is kept: older ones, and any a stopped run left half done, are removed.
    for other in "$STAGE_DIR"/* "$STAGE_DIR"/.partial.*; do
      if [[ "$other" != "$STAGED" && -d "$other" ]]; then
        rm -rf "$other"
      fi
    done
    exit 0
    ;;
  swap)
    # Lines on stderr are notes the app and CLI pass on. The app is swapped in by now, so a CLI link
    # it can't make is one of them, not a failed update.
    STAGED="${STAGE_DIR}/${VERSION}/MacParakeet.app"
    is_version "$STAGED" || fail "${STAGED} isn't a complete, validly signed MacParakeet ${VERSION}; download it again."
    replace_app "$STAGED"
    rm -rf "${STAGE_DIR:?}/${VERSION}"
    remove_old_app
    link_cli || true
    exit 0
    ;;
esac

INSTALL_APP=0
if [[ ! -d "$APP_PATH" ]]; then
  echo "MacParakeet is not installed. Installing ${VERSION}."
  INSTALL_APP=1
else
  if ! INSTALLED_VERSION="$(info_value "$APP_PATH" CFBundleShortVersionString)"; then
    fail "Could not read the installed MacParakeet version."
  fi
  if [[ ! "$INSTALLED_VERSION" =~ $VERSION_PATTERN ]]; then
    fail "The installed MacParakeet version is not a dotted numeric version: ${INSTALLED_VERSION}"
  fi
  if version_greater_than "$VERSION" "$INSTALLED_VERSION"; then
    echo "Updating MacParakeet from ${INSTALLED_VERSION} to ${VERSION}."
    INSTALL_APP=1
  else
    echo "MacParakeet ${INSTALLED_VERSION} is current or newer; skipping app installation."
  fi
fi

if ((INSTALL_APP)); then
  download "${TEMP_DIR}/MacParakeet.app"
  replace_app "${TEMP_DIR}/MacParakeet.app"
fi
remove_old_app
# The removed copy's process keeps running, but not from a MacParakeet.app any more.
if ((MOVED_OUT)) && pgrep -f "^${OLD_APP_PATH}/Contents/MacOS/MacParakeet( |$)" >/dev/null 2>&1; then
  echo "MacParakeet is still running from the removed ${OLD_APP_PATH}: quit it and open ${APP_PATH}."
fi

link_cli || exit 1

case "${SHELL:-/bin/zsh}" in
  */bash)
    if [[ -f "${HOME}/.bash_profile" ]]; then
      PROFILE="${HOME}/.bash_profile"
    elif [[ -f "${HOME}/.bash_login" ]]; then
      PROFILE="${HOME}/.bash_login"
    elif [[ -f "${HOME}/.profile" ]]; then
      PROFILE="${HOME}/.profile"
    else
      PROFILE="${HOME}/.bash_profile"
    fi
    ;;
  *) PROFILE="${HOME}/.zprofile" ;;
esac
PATH_LINE="export PATH=\"\$HOME/.local/bin:\$PATH\""
path_is_configured() {
  [[ -f "$PROFILE" ]] && {
    grep -Fxq "export PATH=\"\$HOME/.local/bin:\$PATH\"" "$PROFILE" ||
      grep -Fxq "export PATH=\"\$HOME/.local/bin:\${PATH}\"" "$PROFILE" ||
      grep -Fxq "export PATH=\"\${HOME}/.local/bin:\$PATH\"" "$PROFILE" ||
      grep -Fxq "export PATH=\"\${HOME}/.local/bin:\${PATH}\"" "$PROFILE"
  }
}
if ! path_is_configured; then
  printf '\n%s\n' "$PATH_LINE" >>"$PROFILE"
  echo "Added ${BIN_DIR} to PATH in ${PROFILE}."
else
  echo "${BIN_DIR} is already configured in ${PROFILE}."
fi

export PATH="${BIN_DIR}:${PATH}"
echo "Run this in your current shell, then use macparakeet-cli:"
printf '  %s\n' "$PATH_LINE"
