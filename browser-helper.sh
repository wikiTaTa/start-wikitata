#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════════════
# wikiTaTa browser helper — install or update the wikiTaTa Chrome extension ("wikiTaTa → App").
# ONE instance: setup.sh (macOS) and onboard-linux.sh both run this file; it also runs on its own:
#   bash <(curl -fsSL https://start.wikitata.com/browser-helper.sh)
#
# What it does:
#   1. Finds Chrome (or Chromium). No browser → nothing to do.
#   2. Downloads the latest public release of the helper (github.com/wikiTaTa/wikitata-browser-extension) into ONE
#      fixed folder, so the extension keeps the same id across updates:
#        macOS  ~/Library/Application Support/wikiTaTa/browser-helper
#        Linux  ${XDG_DATA_HOME:-~/.local/share}/wikitata/browser-helper
#   3. If no Chrome profile has that folder loaded yet, brings Chrome to the front and walks the person through
#      chrome://extensions → Developer mode → Load unpacked (the helper is not on the Chrome Web Store yet), then checks the profile
#      files until Chrome records it.
#   Already loaded → the files are updated in place; the helper's popup offers the one-click reload.
#
# Exit: 0 loaded (or nothing to do), 3 skipped by the person, 4 not loaded after the walk-through, 1 error.
# Env: WT_HELPER_PROFILE_ROOT=<Chrome user-data folder> checks that profile set instead of the default;
#      WT_HELPER_YES=1 answers the install question yes (for a parent installer that already asked);
#      WT_HELPER_NO_WALK=1 installs the files only (tests / beds); WT_HELPER_TAG=vX.Y.Z pins a release.
# ═══════════════════════════════════════════════════════════════════════════════

set -uo pipefail

REPO="wikiTaTa/wikitata-browser-extension"
EXT_NAME="wikiTaTa → App"

G='\033[0;32m'; Y='\033[0;33m'; R='\033[0;31m'; C='\033[0;36m'; D='\033[2m'; BD='\033[1m'; RST='\033[0m'
ok()   { echo -e "  ${G}✓${RST}  $1"; }
warn() { echo -e "  ${Y}⚠${RST}  $1"; }
err()  { echo -e "  ${R}✗${RST}  $1"; }
info() { echo -e "  ${C}→${RST}  $1"; }
dim()  { echo -e "  ${D}$1${RST}"; }
TTY=/dev/tty; { : <"$TTY"; } 2>/dev/null || TTY=/dev/stdin  # a run with no terminal (ssh, a bed) reads stdin instead
ask_yn() { local a; printf "  ${Y}${BD}%s${RST} [y/N]: " "$1"; read -r a <"$TTY" || a=""; case "$a" in y|Y|yes|YES|Yes) return 0 ;; *) return 1 ;; esac; }

OS="$(uname -s)"

# ── 1. Browser + profile folders ──────────────────────────────────────────────
BROWSER=""; PROFILE_ROOTS=()
if [ "$OS" = "Darwin" ]; then
  for a in "/Applications/Google Chrome.app" "$HOME/Applications/Google Chrome.app" /Applications/*.app "$HOME"/Applications/*.app; do
    [ -d "$a" ] || continue
    [ "$(defaults read "$a/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "com.google.Chrome" ] && { CHROME_APP="$a"; BROWSER="$a/Contents/MacOS/Google Chrome"; break; }
  done
  PROFILE_ROOTS=("$HOME/Library/Application Support/Google/Chrome")
  HELPER_DIR="$HOME/Library/Application Support/wikiTaTa/browser-helper"
else
  for b in google-chrome google-chrome-stable chromium chromium-browser; do
    command -v "$b" >/dev/null 2>&1 && { BROWSER="$b"; break; }
  done
  PROFILE_ROOTS=("$HOME/.config/google-chrome" "$HOME/.config/chromium" "$HOME/snap/chromium/common/chromium")
  HELPER_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/wikitata/browser-helper"
  # The Chromium snap cannot read hidden folders in the home folder (~/.local is blocked inside its sandbox, measured on
  # Ubuntu 26.04 with Chromium 158), so Load unpacked could never reach the folder above. Its own ~/snap/chromium/common is
  # readable from inside the snap and from outside.
  _BPATH="$(command -v "$BROWSER" 2>/dev/null)"
  case "$_BPATH $(readlink -f "$_BPATH" 2>/dev/null)" in
    /snap/*|*/usr/bin/snap|*/snapd/snapd) HELPER_DIR="$HOME/snap/chromium/common/wikitata/browser-helper" ;;
  esac
fi

# WT_HELPER_PROFILE_ROOT=<folder> checks that Chrome user-data folder instead (a second Chrome, Beta / Canary, or a test bed).
[ -n "${WT_HELPER_PROFILE_ROOT:-}" ] && PROFILE_ROOTS=("$WT_HELPER_PROFILE_ROOT")

if [ -z "$BROWSER" ]; then
  info "No Chrome found — the browser helper is a Chrome extension, so there is nothing to install here."
  exit 0
fi

# Chrome records an unpacked extension with its folder path in the profile's (Secure) Preferences file. On macOS it
# records the folder's case as it is on disk (an existing ~/Library/Application Support/wikitata makes the path
# ".../wikitata/browser-helper"), and macOS folder names ignore case, so the match ignores case there.
GREP_CASE=""; [ "$OS" = "Darwin" ] && GREP_CASE="-i"
helper_loaded() {
  local root f
  for root in "${PROFILE_ROOTS[@]}"; do
    [ -d "$root" ] || continue
    for f in "$root"/*/"Secure Preferences" "$root"/*/Preferences; do
      [ -f "$f" ] || continue
      grep -q $GREP_CASE -F "\"$HELPER_DIR\"" "$f" 2>/dev/null && return 0
    done
  done
  return 1
}

installed_version() { sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$HELPER_DIR/manifest.json" 2>/dev/null | head -1; }

# ── 2. Latest release → the fixed folder ──────────────────────────────────────
TAG="${WT_HELPER_TAG:-}"
if [ -z "$TAG" ]; then
  # The /releases/latest redirect names the tag; no API call, so no API rate limit.
  TAG="$(curl -fsSI --max-time 20 "https://github.com/$REPO/releases/latest" 2>/dev/null \
        | tr -d '\r' | sed -nE 's#^[Ll]ocation: .*/releases/tag/(v[0-9][0-9A-Za-z.-]*)$#\1#p' | tail -1)"
fi
HAVE="$(installed_version)"
WANT="${TAG#v}"
LOADED=0; helper_loaded && LOADED=1

if [ "$LOADED" = 1 ] && { [ -z "$WANT" ] || [ "$HAVE" = "$WANT" ]; }; then
  ok "wikiTaTa browser helper is installed in Chrome — ${HAVE:-version unknown}"
  exit 0
fi

if [ "$LOADED" = 0 ] && [ "${WT_HELPER_YES:-}" != 1 ]; then
  dim "The helper opens wikiTaTa links in the wikiTaTa app (or in one wikiTaTa tab instead of many),"
  dim "and keeps a tab alive while a long job runs on it. About 1 MB, from wikiTaTa's public GitHub."
  echo ""
  ask_yn "Add the wikiTaTa browser helper to Chrome?" || { info "Skipped — run this any time: bash <(curl -fsSL https://start.wikitata.com/browser-helper.sh)"; exit 3; }
fi

if [ -z "$TAG" ]; then
  if [ -f "$HELPER_DIR/manifest.json" ]; then warn "Couldn't reach GitHub for the latest helper — keeping the copy you have (${HAVE})."
  else err "Couldn't reach GitHub to download the helper — check the connection and run this again."; exit 1; fi
elif [ "$HAVE" != "$WANT" ]; then
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/wt-helper.XXXXXX")"
  trap 'rm -rf "$TMP"' EXIT
  info "Downloading the browser helper $TAG..."
  if ! curl -fsSL --max-time 120 -o "$TMP/helper.tar.gz" "https://codeload.github.com/$REPO/tar.gz/refs/tags/$TAG"; then
    err "The helper download failed — run this again in a minute."; exit 1
  fi
  mkdir -p "$TMP/x" && tar -xzf "$TMP/helper.tar.gz" -C "$TMP/x" 2>/dev/null || { err "The helper download was damaged."; exit 1; }
  SRC="$(dirname "$(find "$TMP/x" -maxdepth 2 -name manifest.json | head -1)")"
  if [ ! -f "$SRC/manifest.json" ] || ! grep -qF "\"name\": \"$EXT_NAME\"" "$SRC/manifest.json"; then
    err "The download is not the wikiTaTa helper — nothing was changed."; exit 1
  fi
  # Replace the files in place, keeping the folder itself: Chrome ties the extension's id to this path.
  mkdir -p "$HELPER_DIR"
  find "$HELPER_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null
  cp -R "$SRC"/. "$HELPER_DIR"/ || { err "Could not write $HELPER_DIR."; exit 1; }
  ok "Browser helper $TAG saved to $HELPER_DIR"
fi

if [ "$LOADED" = 1 ]; then
  ok "Chrome already uses this folder — open the helper's menu in Chrome and click Reload to switch to $(installed_version)."
  exit 0
fi
[ "${WT_HELPER_NO_WALK:-}" = 1 ] && { info "Files installed; Chrome step skipped (WT_HELPER_NO_WALK=1)."; exit 0; }

# ── 3. Walk the person through Load unpacked ──────────────────────────────────
COPIED=0
if [ "$OS" = "Darwin" ]; then printf '%s' "$HELPER_DIR" | pbcopy 2>/dev/null && COPIED=1
elif command -v wl-copy >/dev/null 2>&1; then printf '%s' "$HELPER_DIR" | wl-copy 2>/dev/null && COPIED=1
elif command -v xclip >/dev/null 2>&1; then printf '%s' "$HELPER_DIR" | xclip -selection clipboard 2>/dev/null && COPIED=1
fi
# Bring Chrome to the front. Chrome does not open a chrome:// page handed to it from outside (seen on Chrome 158: a
# New Tab opens instead), so the person types the address; it is step 1 below.
if [ "$OS" = "Darwin" ]; then open -a "$CHROME_APP" >/dev/null 2>&1
else ("$BROWSER" >/dev/null 2>&1 &); fi

echo ""
echo -e "  ${BD}Chrome is opening. Four steps there:${RST}"
echo ""
echo -e "   ${BD}1.${RST} In the address bar, type ${BD}chrome://extensions${RST} and press Return."
echo -e "   ${BD}2.${RST} Turn on ${BD}Developer mode${RST} (switch at the top right)."
echo -e "   ${BD}3.${RST} Click ${BD}Load unpacked${RST} (top left)."
if [ "$OS" = "Darwin" ]; then
  echo -e "   ${BD}4.${RST} Press ${BD}⌘ Shift G${RST}, paste with ${BD}⌘ V${RST}$([ $COPIED = 1 ] && echo " (the folder is on your clipboard)"), press Return, then click ${BD}Select${RST}."
else
  echo -e "   ${BD}4.${RST} Type or paste the folder below$([ $COPIED = 1 ] && echo " (it is on your clipboard)"), then click ${BD}Select${RST} / ${BD}Open${RST}."
fi
echo ""
dim "Folder: $HELPER_DIR"
echo ""

for attempt in 1 2; do
  read -r -p "  Press Enter when \"$EXT_NAME\" shows on the Extensions page... " _ <"$TTY" || true
  for _i in 1 2 3 4 5 6 7 8 9 10; do helper_loaded && break; sleep 1; done
  if helper_loaded; then ok "wikiTaTa browser helper is installed in Chrome — $(installed_version)"; exit 0; fi
  [ $attempt = 1 ] && warn "Chrome hasn't recorded it yet. Check that the folder above is the one you picked, then try once more."
done
warn "The helper isn't loaded in Chrome yet. wikiTaTa still works; add it later with:"
dim "bash <(curl -fsSL https://start.wikitata.com/browser-helper.sh)"
exit 4
