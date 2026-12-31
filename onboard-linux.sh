#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════════
# wikiTaTa — Linux Onboarding. THE one Linux installer (S1253, task 81e3f575; One Instance Law).
# Reached two ways, both ending here:
#   1. my.wikitata.com/setup → `bash <(curl -fsSL https://my.wikitata.com/i/<CODE>)` → setup.sh, which hands off to
#      this script on Linux, carrying WT_USERNAME + WT_JWT (your sign-in) + the tenant pair WT_TENANT_URL / WT_SB_ANON_KEY.
#   2. An invite activation link: WT_ACTIVATION_TOKEN + WT_USERNAME set, then
#        bash <(curl -fsSL https://start.wikitata.com/onboard-linux.sh)
# The wikiTaTa MCP is hosted (https://mcp.wikitata.com/mcp); nothing MCP-related runs on this machine. MCP
# registration + the golden bundle come from wt-connect.sh, the same step macOS runs.
#
# Self-healing: every stage retries on failure, traces the cause, and
# attempts an automatic fix before surfacing an inline confirm prompt.
# NOTHING proceeds silently on error. NOTHING is auto-confirmed destructive.
# Every configured service is written to user_service_configs in the DB
# AND to ~/.config/wikitata/install.jsonl locally (both are truth).
# ═══════════════════════════════════════════════════════════════════════════════

set -uo pipefail
export -n WT_JWT WT_ACTIVATION_TOKEN 2>/dev/null || true   # the sign-in stays in this shell: no program we start gets it in its environment
WT_BASE="${WT_BASE:-https://start.wikitata.com}"

# --remove: takes wikiTaTa's rules, checks and sign-in off this computer; what was here before comes back. Node, Claude Code and packages stay.
#   curl -fsSL https://start.wikitata.com/onboard-linux.sh | bash -s -- --remove
if [ "${1:-}" = --remove ]; then
  # Node came with nvm, which a shell started by a pipe does not load.
  command -v node >/dev/null 2>&1 || { export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"; [ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"; }
  command -v node >/dev/null 2>&1 || { echo "  Not done: Node is not on this computer, and taking wikiTaTa out needs it. Nothing was changed." >&2; exit 1; }
  WT_OUT="$HOME/.local/share/wikitata/take-out.mjs"; mkdir -p "$(dirname "$WT_OUT")"
  curl -fsSL --max-time 30 "${WT_BASE:-https://start.wikitata.com}/wt-take-out.mjs" -o "${WT_OUT%.mjs}-new.mjs" && node --check "${WT_OUT%.mjs}-new.mjs" && mv "${WT_OUT%.mjs}-new.mjs" "$WT_OUT"
  rm -f "${WT_OUT%.mjs}-new.mjs"
  [ -f "$WT_OUT" ] || { echo "  This computer could not reach wikiTaTa. Check the internet connection, then try again." >&2; exit 1; }
  if WT_SAID="$(node "$WT_OUT" out)"; then
    echo "  wikiTaTa is off this computer. Your files, chats and cards are all still there."
    printf '%s\n' "$WT_SAID" | sed -n -e 's/^wt:kept=/  You changed this, so it stays: /p' -e 's/^wt:copies=/  Copies: /p' -e 's/^wt:unsent=/  Not sent to wikiTaTa, kept for you: /p'
    rm -f "$WT_OUT"; rmdir "$(dirname "$WT_OUT")" 2>/dev/null; exit 0
  fi
  echo "  Not done: $(printf '%s\n' "$WT_SAID" | sed -n 's/^wt:detail=//p')." >&2; exit 1
fi

# Nothing ends in silence (task 6ba010b2): the whole set-up below is one try. When a step that later steps need did not work it stops,
# says why, and tries again in the SAME run, because a setup code works once. What is done already is passed over.
until WT_AGAIN="$(curl -fsSL --max-time 30 "$WT_BASE/wt-again.sh")" && [ -n "$WT_AGAIN" ]; do
  printf '\n  This computer could not reach wikiTaTa. Check the internet connection.\n  Press Enter to try again, q to stop: '
  read -r _k </dev/tty || exit 1; [ "$_k" = q ] && exit 1
done
eval "$WT_AGAIN"; WT_AGAIN=""
WT_STEP="$(mktemp "${TMPDIR:-/tmp}/wt-step.XXXXXX")" || { echo "  There is no room for temporary files on this computer." >&2; exit 1; }
trap 'rm -f "$WT_STEP" "$WT_STEP".*' EXIT

wt_try() (
trap - EXIT; trap 'printf "cancelled\n%s\n" "$STEP_NAME" >"$WT_STEP"; exit 130' INT
STEP_NAME="wikiTaTa set-up"

# ── Globals ──────────────────────────────────────────────────────────────────
WT_USERNAME="${WT_USERNAME:-}"
WT_ACTIVATION_TOKEN="${WT_ACTIVATION_TOKEN:-}"
WT_JWT="${WT_JWT:-}"
WT_DEVICE_ID=""
WT_SB_URL="${WT_SB_URL:-https://onoujmfhlrhvcqzjniei.supabase.co}"
# Tenant plane (user rows, RLS by the sign-in's sub): address + publishable key travel as ONE pair (task f0bb02cc).
# The /i/<code> shim sets both; with only part of the pair, the built-in pair (same as setup.sh) is used.
WT_TENANT_URL_DEFAULT="https://qfvnynyjeydxchtrwznk.supabase.co"
WT_TENANT_KEY_DEFAULT="sb_publishable_xizlPDZaiw3dusGhPqul3A_28vmrpfu"
if [ -n "${WT_TENANT_URL:-}" ] && [ -n "${WT_SB_ANON_KEY:-}" ]; then
  WT_TENANT_KEY="$WT_SB_ANON_KEY"
else
  WT_TENANT_URL="$WT_TENANT_URL_DEFAULT"; WT_TENANT_KEY="$WT_TENANT_KEY_DEFAULT"
fi
WT_NODE_VERSION="${WT_NODE_VERSION:-20}"
WT_CONFIG_DIR="$HOME/.config/wikitata"
WT_LOCAL_LOG="$WT_CONFIG_DIR/install.jsonl"
PLATFORM="linux"
STAGE=0
TOTAL=16
ERRORS=0
PKG_MGR=""
PKG_INSTALL=""
DISTRO=""

# ── Colors ───────────────────────────────────────────────────────────────────
R='\033[0;31m'; G='\033[0;32m'; Y='\033[0;33m'
C='\033[0;36m'; D='\033[2m';    BD='\033[1m';  RST='\033[0m'
OK="${G}✓${RST}"; FAIL="${R}✗${RST}"; WARN="${Y}⚠${RST}"; ARROW="${C}→${RST}"

# ── Helpers ──────────────────────────────────────────────────────────────────
ok()    { printf "  ${OK}  %s\n" "$1"; }
fail()  { printf "  ${FAIL}  %s\n" "$1" >&2; ERRORS=$((ERRORS + 1)); }
warn()  { printf "  ${WARN}  %s\n" "$1"; }
info()  { printf "  ${ARROW}  %s\n" "$1"; }
dim()   { printf "  ${D}%s${RST}\n" "$1"; }
blank() { echo ""; }
has()   { command -v "$1" >/dev/null 2>&1; }
# A stop is never silent (Dec 17 2026): it says what failed and where the full output is, keeps a record on this
# machine, and tells the person's wikiTaTa account which step failed (the onboard:status row), so the failure can be
# seen and fixed without this terminal. A failure after the account link reaches it; one before it stays in the log.
# die <words> [reason code of wt-again.sh]
die()   {
  printf '%s\n%s\n%s\n' "${2:-unknown}" "$STEP_NAME" "$(oneline "$1")" >"$WT_STEP"
  printf "\n  ${R}${BD}Setup stopped at step %s of %s: %s${RST}\n" "$STAGE" "$TOTAL" "$1" >&2
  printf "  ${D}What happened is saved in %s${RST}\n" "$WT_LOCAL_LOG" >&2
  log_local "stage$STAGE" "fatal" "$(oneline "$1")"
  type wt_svc_upsert >/dev/null 2>&1 && wt_svc_upsert "onboard:status" "null" "$WT_CONFIG_DIR" "failed" "step $STAGE: $(oneline "$1")" 2>/dev/null
  exit 1
}
# one line of plain text that is safe inside the JSON these records are written as
oneline() { printf '%s' "$1" | tr '\n\r\t' '   ' | tr -d '"\\' | cut -c1-300; }

step_header() {
  STAGE=$((STAGE + 1)); STEP_NAME="$1"
  clear
  printf "\n\n"
  printf "  ${D}══════════════════════════════════════════════════════════════${RST}\n"
  printf "  ${BD}wikiTaTa Onboarding — Linux${RST}  ${D}step %d of %d${RST}\n" "$STAGE" "$TOTAL"
  printf "  ${D}══════════════════════════════════════════════════════════════${RST}\n\n"
  printf "  ${BD}${C}%s${RST}\n" "$1"
  printf "  ${D}%s${RST}\n\n" "$2"
}

# A question already answered in this run is not asked again after Try again.
asked() { grep -qxF -- "$1" "$WT_STEP.asked" 2>/dev/null; }
confirm() {
  asked "$1" && return 1; printf '%s\n' "$1" >>"$WT_STEP.asked"
  blank
  printf "  ${Y}${BD}%s${RST}\n" "${1:-Proceed?}"
  printf "  [yes / no]: "
  read -r _REPLY
  case "$_REPLY" in yes|y) return 0 ;; *) return 1 ;; esac
}

log_local() {
  local stage="$1" status="$2" detail="${3:-}"
  mkdir -p "$WT_CONFIG_DIR"
  printf '{"ts":"%s","stage":"%s","status":"%s","detail":"%s","platform":"%s","user":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$stage" "$status" "$detail" "$PLATFORM" "$WT_USERNAME" \
    >> "$WT_LOCAL_LOG" 2>/dev/null || true
}

wt_svc_upsert() {
  # Write a service row to user_service_configs via Supabase REST.
  # Best-effort — logs locally on failure, never blocks install.
  # Post-activation: device_id set but no JWT, so REST calls fail gracefully to local log.
  local svc="$1" port="${2:-null}" path="${3:-null}" status="${4:-active}" detail="${5:-}"
  [ -z "$WT_JWT" ] && {
    log_local "db:$svc" "skipped" "no_jwt"; return 0
  }
  local payload
  # The tenant plane's key column is service_slug (`service` is generated from it, and writing it is refused);
  # device_id makes a re-run update its own row (unique user_id + device_id + service_slug).
  local dev="null"; [ -n "$WT_DEVICE_ID" ] && dev="\"$WT_DEVICE_ID\""
  payload=$(printf '{"service_slug":"%s","device_id":%s,"port":%s,"local_path":"%s","status":"%s","created_by":"%s","config":{"detail":"%s","platform":"%s"}}' \
    "$svc" "$dev" "$port" "$path" "$status" "$WT_USERNAME" "$detail" "$PLATFORM")
  if printf 'header = "Authorization: Bearer %s"\n' "$WT_JWT" | curl -sf --max-time 10 \
       -X POST "${WT_TENANT_URL}/rest/v1/user_service_configs?on_conflict=user_id,device_id,service_slug" \
       -H "apikey: ${WT_TENANT_KEY}" \
       -H "Content-Profile: wikitata" \
       -K - \
       -H "Content-Type: application/json" \
       -H "Prefer: resolution=merge-duplicates" \
       -d "$payload" >/dev/null 2>&1; then
    log_local "db:$svc" "ok" "$detail"
  else
    fail "Status row $svc was refused by wikiTaTa (network or sign-in)"
    log_local "db:$svc" "refused" "$detail"
  fi
}

retry() {
  # retry <attempts> <initial_delay_s> <command...>
  local attempts="$1" delay="$2"; shift 2
  local i=1
  while [ "$i" -le "$attempts" ]; do
    if "$@"; then return 0; fi
    if [ "$i" -lt "$attempts" ]; then
      warn "Attempt $i/$attempts failed — retrying in ${delay}s..."
      sleep "$delay"
      delay=$((delay * 2))
    fi
    i=$((i + 1))
  done
  return 1
}

find_free_port() {
  local start="${1:-3000}" end="${2:-3099}"
  for p in $(seq "$start" "$end"); do
    if ! ss -tlnp 2>/dev/null | grep -q ":${p} " && \
       ! lsof -ti:"$p" >/dev/null 2>&1; then
      echo "$p"; return 0
    fi
  done
  die "No free port in range $start–$end. Check running services with: ss -tlnp"
}

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 0 — Identity & Prerequisites
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Identity & Prerequisites" \
  "Verifying your wt-demo credentials and environment"

# Refuse root BEFORE anything is spent (the activation below is one-time).
[ "$(id -u)" != "0" ] || die \
  "Do not run as root. Log in as your regular user account."
[ -n "$WT_USERNAME" ] || die \
  "WT_USERNAME not set. Run the command from https://my.wikitata.com/setup"
[ -n "$WT_JWT" ] || [ -n "$WT_ACTIVATION_TOKEN" ] || die \
  "No sign-in for this run. Open https://my.wikitata.com/setup and run the command it gives you."

ok "Username: $WT_USERNAME"
ok "Platform: Linux"

# Generate selfheal token early so we can register its hash atomically with device activation.
SELFHEAL_TOKEN_FILE="$WT_CONFIG_DIR/selfheal-token"
if [ ! -s "$SELFHEAL_TOKEN_FILE" ]; then
  mkdir -p "$WT_CONFIG_DIR"
  umask 077
  openssl rand -hex 32 > "$SELFHEAL_TOKEN_FILE" 2>/dev/null \
    || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$SELFHEAL_TOKEN_FILE"
  chmod 600 "$SELFHEAL_TOKEN_FILE"
fi
SELFHEAL_HASH=$(tr -d '\n' < "$SELFHEAL_TOKEN_FILE" | sha256sum | cut -d' ' -f1)

if [ -f "$WT_STEP.activated" ]; then WT_DEVICE_ID="$(cat "$WT_STEP.activated")"; ok "Signed in to wikiTaTa already"; else
# Exchange activation token → device_id + CACP token (one-time; token consumed on
# success). S549: the response is the ONLY delivery of the CACP coordination token
# (anon bootstrap RPC revoked) — capture it NOW or it is lost until a new invite.
# Payload travels over stdin, never argv (ps must not see the token).
info "Validating activation token with wikiTaTa..."
_HOSTNAME="$(hostname 2>/dev/null || echo unknown)"
# /setup runs carry the sign-in JWT (mode setup, same exchange setup.sh makes on macOS); invite links carry an
# activation token (mode installer).
if [ -n "$WT_JWT" ]; then
  _ACT_MODE="setup"; _ACT_FIELD="jwt"; _ACT_CRED="$WT_JWT"
else
  _ACT_MODE="installer"; _ACT_FIELD="token"; _ACT_CRED="$WT_ACTIVATION_TOKEN"
fi
ACTIVATE_RESP=$(printf '{"%s":"%s","username":"%s","mode":"%s","selfheal_token_hash":"%s","hostname":"%s","platform":"linux","device_label":"%s"}' \
    "$_ACT_FIELD" "$_ACT_CRED" "${WT_USERNAME}" "$_ACT_MODE" "${SELFHEAL_HASH}" "${_HOSTNAME}" "${_HOSTNAME}" \
  | curl -s --max-time 25 -w '\n%{http_code}' \
  -X POST "${WT_SB_URL}/functions/v1/activate" \
  -H "Content-Type: application/json" --data-binary @- \
  2>/dev/null); _ACT_HTTP="${ACTIVATE_RESP##*$'\n'}"; ACTIVATE_RESP="${ACTIVATE_RESP%$'\n'*}"
case "$_ACT_HTTP" in 2??) _ACT_WHY="" ;; 401|403) _ACT_WHY=signed-out ;; ''|000) _ACT_WHY=offline ;; *) _ACT_WHY=server ;; esac
[ -z "$_ACT_WHY" ] || die \
  "The sign-in could not be checked with wikiTaTa." "$_ACT_WHY"

ACTIVATE_OK=$(printf '%s' "$ACTIVATE_RESP" | grep -o '"ok":true' || true)
[ -n "$ACTIVATE_OK" ] || {
  ACTIVATE_ERR=$(printf '%s' "$ACTIVATE_RESP" | grep -oE '"error":"[^"]+"' | head -1)
  die "Activation failed. ${ACTIVATE_ERR:-Open https://my.wikitata.com/setup and run the fresh command it gives you}" signed-out
}

# S1253: the exchange returns a PLACEHOLDER device_id when it could not register the device (a brand-new account has no
# entity yet — measured on a fresh Ubuntu guest, Oct 6 2026). Only a registered id is kept; otherwise the first Claude
# session registers this device, exactly as on macOS.
if printf '%s' "$ACTIVATE_RESP" | grep -q '"device_registered":true'; then
  WT_DEVICE_ID=$(printf '%s' "$ACTIVATE_RESP" | grep -oE '"device_id":"[0-9a-f-]+"' | grep -oE '[0-9a-f-]{36}' | head -1)
  ok "Activation confirmed — device registered (${WT_DEVICE_ID})"
else
  WT_DEVICE_ID=""
  ok "Activation confirmed — this device registers in your first Claude session"
fi
log_local "stage0" "activated" "device:${WT_DEVICE_ID}"

# CACP coordination token → config dir (0600). Never echoed, never in argv.
WT_CACP_TMP=$(printf '%s' "$ACTIVATE_RESP" | grep -oE '"cacp_token":"[0-9a-f]+"' | grep -oE '[0-9a-f]{32,128}' | head -1)
if [ -n "$WT_CACP_TMP" ]; then
  ( umask 077 && printf '%s\n' "$WT_CACP_TMP" > "$WT_CONFIG_DIR/cacp-token" )
  unset WT_CACP_TMP
  ok "CACP coordination token stored ($WT_CONFIG_DIR/cacp-token)"
  log_local "stage0" "cacp_stored" "file:$WT_CONFIG_DIR/cacp-token"
else
  warn "CACP token not delivered — coordination features need a re-issued invite"
  log_local "stage0" "cacp_missing" ""
fi
ACTIVATE_RESP=""; _ACT_CRED=""

printf '%s' "$WT_DEVICE_ID" >"$WT_STEP.activated"
fi

# Filesystem write probe — we record what we can and can't touch
FS_HOME_WRITE=false; FS_USR_LOCAL=false; FS_OPT=false
touch "$HOME/.wt_write_probe_$$" 2>/dev/null && { FS_HOME_WRITE=true; rm -f "$HOME/.wt_write_probe_$$"; }
touch /usr/local/.wt_probe_$$ 2>/dev/null && { FS_USR_LOCAL=true; rm -f /usr/local/.wt_probe_$$; } || true
touch /opt/.wt_probe_$$ 2>/dev/null && { FS_OPT=true; rm -f /opt/.wt_probe_$$; } || true

$FS_HOME_WRITE || die "Cannot write to home directory ($HOME). Check permissions."
ok "Filesystem: home writable ✓  /usr/local writable: $FS_USR_LOCAL  /opt writable: $FS_OPT"

mkdir -p "$WT_CONFIG_DIR"
chmod 700 "$WT_CONFIG_DIR"
log_local "stage0" "preflight_pass" "home_write:$FS_HOME_WRITE usr_local:$FS_USR_LOCAL opt:$FS_OPT"

sleep 1

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 1 — Platform Detection
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Platform Detection" \
  "Finding your Linux distro and package manager"

ARCH="$(uname -m)"
ok "Architecture: $ARCH"

if [ -f /etc/os-release ]; then
  . /etc/os-release
  DISTRO="${ID:-unknown}"
  ok "Distro: ${PRETTY_NAME:-$DISTRO}"
else
  DISTRO="unknown"
  warn "Cannot detect distro (/etc/os-release missing)"
fi

if has apt-get; then
  PKG_MGR="apt"; PKG_INSTALL="sudo apt-get install -y"
  ok "Package manager: apt"
elif has dnf; then
  PKG_MGR="dnf"; PKG_INSTALL="sudo dnf install -y"
  ok "Package manager: dnf"
elif has pacman; then
  PKG_MGR="pacman"; PKG_INSTALL="sudo pacman -S --noconfirm"
  ok "Package manager: pacman"
elif has zypper; then
  PKG_MGR="zypper"; PKG_INSTALL="sudo zypper install -y"
  ok "Package manager: zypper"
else
  die "No supported package manager found (apt/dnf/pacman/zypper). Install one first."
fi

log_local "stage1" "detected" "distro:$DISTRO pkg:$PKG_MGR arch:$ARCH"
wt_svc_upsert "platform:linux" "null" "$DISTRO" "active" "$PKG_MGR/$ARCH"
sleep 0.5

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 2 — System Dependencies
# ═══════════════════════════════════════════════════════════════════════════════
step_header "System Dependencies" \
  "git, curl, build tools — required by Node.js and Claude Code"

# apt (Dec 17 2026): a machine whose package list is older than the newest security update asks the mirror for a
# version it no longer has (404), so the install must refresh the list first. Another update running (Software
# Updater, unattended-upgrades on a fresh desktop) holds the package lock: wait for it instead of failing. On a failure
# the person sees apt's own error lines, and the whole output is kept in apt.log next to the install record.
APT_LOG="$WT_CONFIG_DIR/apt.log"
apt_install() {
  mkdir -p "$WT_CONFIG_DIR"; : > "$APT_LOG"
  local lock=(-o DPkg::Lock::Timeout=600)
  info "Refreshing the package list (waits for any other update to finish)..."
  sudo apt-get "${lock[@]}" update >>"$APT_LOG" 2>&1 || warn "The package list did not refresh completely — trying the install anyway"
  info "Installing $*..."
  if retry 2 5 sudo DEBIAN_FRONTEND=noninteractive apt-get "${lock[@]}" install -y "$@" >>"$APT_LOG" 2>&1; then
    ok "$* installed"; log_local "stage$STAGE" "ok" "apt install $*"; return 0
  fi
  local why; why=$(grep -E '^(E|Err):' "$APT_LOG" | awk '!seen[$0]++' | tail -3)
  fail "Could not install $* with apt"
  [ -n "$why" ] && printf '%s\n' "$why" | sed 's/^/       /' >&2
  dim "Full apt output: $APT_LOG"
  log_local "stage$STAGE" "apt_failed" "$(oneline "${why:-apt install $* failed}")"
}

# Only what is missing (Dec 30 2026): a computer that has it all is asked for no password. jq and python3 are read by the starter
# kit's safety checks (S1314, task 147badf1), so without them the set-up stops here instead of ending with dead checks.
MISSING=()
for _t in git curl jq python3; do has "$_t" || { [ "$PKG_MGR/$_t" = pacman/python3 ] && _t=python; MISSING+=("$_t"); }; done
if [ "${#MISSING[@]}" -gt 0 ]; then
  if ! sudo -n true 2>/dev/null; then
    info "Linux asks for a password now: the one of this computer's user \"$(id -un)\", the one you sign in with."
    dim "It is for installing ${MISSING[*]} from your Linux system's own store. wikiTaTa does not see or keep it."
    sudo -v || die "Not installed: ${MISSING[*]}" password
  fi
  if [ "$PKG_MGR" = apt ]; then apt_install "${MISSING[@]}"
  else mkdir -p "$WT_CONFIG_DIR"; info "Installing ${MISSING[*]}..."; retry 3 2 $PKG_INSTALL "${MISSING[@]}" >"$APT_LOG" 2>&1 || fail "Could not install ${MISSING[*]} (see $APT_LOG)"; fi
fi
online() { curl -fsS -m 10 -o /dev/null "$WT_BASE/wt-again.sh" 2>/dev/null && echo unknown || echo offline; }
for _t in git curl jq python3; do has "$_t" || die "$_t is still missing (see $APT_LOG)" "$(online)"; done
ok "git $(git --version | cut -d' ' -f3)"
ok "curl $(curl --version | head -1 | cut -d' ' -f2)"

log_local "stage2" "deps_ok" "git:$(git --version | cut -d' ' -f3)"

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 2b — Browser: Chrome or Chromium (S1115, task dd2ad641) — installed only with a yes
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Web Browser" \
  "wikiTaTa and its browser helper are built and tested on Chrome / Chromium"

BROWSER_BIN=""
for b in google-chrome google-chrome-stable chromium chromium-browser; do has "$b" && { BROWSER_BIN="$b"; break; }; done
if [ -n "$BROWSER_BIN" ]; then
  ok "$BROWSER_BIN — $("$BROWSER_BIN" --version 2>/dev/null | head -1)"
elif confirm "No Chrome or Chromium found. Install Chromium from your package manager ($PKG_MGR)?"; then
  case "$PKG_MGR" in
    apt)    $PKG_INSTALL chromium >/dev/null 2>&1 || $PKG_INSTALL chromium-browser >/dev/null 2>&1 ;;
    dnf|pacman|zypper) $PKG_INSTALL chromium >/dev/null 2>&1 ;;
  esac
  for b in chromium chromium-browser; do has "$b" && { BROWSER_BIN="$b"; break; }; done
  if [ -n "$BROWSER_BIN" ]; then ok "$BROWSER_BIN installed — $("$BROWSER_BIN" --version 2>/dev/null | head -1)"
  else warn "Chromium did not install — any current browser works; Chrome: https://www.google.com/chrome"; fi
else
  info "Skipped — any current browser works; Chrome: https://www.google.com/chrome"
fi
log_local "stage2b" "browser" "${BROWSER_BIN:-none}"

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 2c — wikiTaTa desktop app (optional; task 29d56685: the ONE desktop installer, my.wikitata.com/i/desktop.sh)
# ═══════════════════════════════════════════════════════════════════════════════
step_header "wikiTaTa desktop app (optional)" \
  "wikiTaTa in its own window — it keeps itself up to date"
if [ -z "$WT_JWT" ]; then
  info "Skipped — the download needs your sign-in; run the command from https://my.wikitata.com/setup"
elif confirm "Install the wikiTaTa desktop app?"; then
  _DESK_SH="$(curl -fsSL --max-time 30 https://my.wikitata.com/i/desktop.sh 2>/dev/null || true)"
  # The sign-in reaches the installer as a variable in its own script text: never argv, never the environment.
  if [ -n "$_DESK_SH" ] && { printf "WT_DESKTOP_JWT='%s'\n" "$WT_JWT"; printf '%s\n' "$_DESK_SH"; } | sh; then
    ok "wikiTaTa desktop app installed"; log_local "stage2c" "ok" "desktop"
  else
    fail "The desktop app didn't install (see the installer's message above) — wikiTaTa works in your browser"
    log_local "stage2c" "fail" "desktop"
  fi
  _DESK_SH=""
else
  info "Skipped — wikiTaTa works in your browser at https://my.wikitata.com"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 2d — wikiTaTa browser helper (task dd2ad641): the ONE helper installer, browser-helper.sh (setup.sh runs it too)
# ═══════════════════════════════════════════════════════════════════════════════
step_header "wikiTaTa browser helper (optional)" \
  "A small Chrome extension that opens wikiTaTa links in the app, or in one wikiTaTa tab"
if asked helper; then info "Passed over: it was answered before"; else
echo helper >>"$WT_STEP.asked"
_HELPER_SH="$(curl -fsSL --max-time 30 "${WT_BASE:-https://start.wikitata.com}/browser-helper.sh" 2>/dev/null || true)"
if [ -z "$_HELPER_SH" ]; then
  warn "Couldn't download the browser helper installer — add it later: bash <(curl -fsSL https://start.wikitata.com/browser-helper.sh)"
  log_local "stage2d" "skip" "helper-download"
else
  bash <(printf '%s\n' "$_HELPER_SH"); _HELPER_RC=$?
  case "$_HELPER_RC" in
    0) log_local "stage2d" "ok" "helper" ;;
    3|4) log_local "stage2d" "skip" "helper" ;;
    *) fail "The browser helper didn't install (see above) — wikiTaTa works in your browser"; log_local "stage2d" "fail" "helper" ;;
  esac
fi
_HELPER_SH=""
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 3 — Node.js via nvm
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Node.js v${WT_NODE_VERSION} LTS" \
  "Installed via nvm — portable, user-level, no sudo needed"

NVM_DIR="${NVM_DIR:-$HOME/.nvm}"

install_nvm() {
  info "Installing nvm..."
  if retry 3 3 curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash >/dev/null 2>&1; then
    export NVM_DIR="$HOME/.nvm"
    # shellcheck disable=SC1091
    [ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
    has nvm && ok "nvm installed" || die "nvm installed but not loadable — open a new terminal and re-run"
  else
    die "Node could not be downloaded" "$(online)"
  fi
}

[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh" || install_nvm

if has node; then
  CURRENT_NODE="$(node -v | tr -d 'v' | cut -d. -f1)"
  if [ "$CURRENT_NODE" -ge "$WT_NODE_VERSION" ]; then
    ok "Node.js $(node -v) — meets v${WT_NODE_VERSION}+ requirement"
  else
    warn "Node.js $(node -v) is below v${WT_NODE_VERSION}. Upgrading..."
    nvm install "$WT_NODE_VERSION" && nvm use "$WT_NODE_VERSION" && nvm alias default "$WT_NODE_VERSION" \
      && ok "Node.js upgraded to $(node -v)" \
      || die "nvm upgrade to v${WT_NODE_VERSION} failed"
  fi
else
  info "Installing Node.js v${WT_NODE_VERSION} LTS..."
  nvm install "$WT_NODE_VERSION" && nvm alias default "$WT_NODE_VERSION" \
    && ok "Node.js $(node -v)" \
    || die "Node could not be installed" "$(online)"
fi

NODE_PATH="$(command -v node)"
NPM_PATH="$(command -v npm)"
ok "npm $(npm -v) at $NPM_PATH"

log_local "stage3" "node_ok" "version:$(node -v) path:$NODE_PATH"
wt_svc_upsert "runtime:node" "null" "$NODE_PATH" "active" "v$(node -v | tr -d 'v')"

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 4 — Claude Code CLI
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Claude Code" \
  "The AI assistant — installed globally via npm"

if has claude; then
  ok "Claude Code — already installed ($(claude --version 2>/dev/null || echo 'unknown version'))"
else
  info "Installing Claude Code..."
  if retry 3 5 npm install -g @anthropic-ai/claude-code --quiet 2>/dev/null; then
    has claude && ok "Claude Code installed" || die "Claude Code not found after install — check npm global path"
  else
    die "Claude Code could not be installed" "$(online)"
  fi
fi

CLAUDE_PATH="$(command -v claude)"
log_local "stage4" "claude_ok" "path:$CLAUDE_PATH"
wt_svc_upsert "cli:claude-code" "null" "$CLAUDE_PATH" "active" "$(claude --version 2>/dev/null | head -1)"

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 5 — wikiTaTa repo (optional: self-heal tools)
# ═══════════════════════════════════════════════════════════════════════════════
step_header "wikiTaTa repo (optional)" \
  "Self-heal tools only — the wikiTaTa MCP is hosted, nothing to build here"

# S1253: the MCP is hosted (mcp.wikitata.com), so no local MCP server is cloned or built. The private repo only carries
# the self-heal poller; the clone is non-interactive (it used to wait on a GitHub password prompt on a fresh machine)
# and a miss is a warning, as on macOS.
WT_REPO_DIR="$HOME/git/wikitata"
if [ -d "$WT_REPO_DIR/.git" ]; then
  ok "Repo found at $WT_REPO_DIR — pulling latest"
  ( cd "$WT_REPO_DIR" && GIT_TERMINAL_PROMPT=0 git pull --quiet ) || warn "git pull failed — continuing with existing code"
else
  mkdir -p "$HOME/git"
  if GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15" \
       git clone --depth 1 --quiet git@github.com:wikiTaTa/wikitata.git "$WT_REPO_DIR" </dev/null 2>/dev/null; then
    ok "Cloned to $WT_REPO_DIR"
  else
    warn "Repo not cloned (no GitHub key for it yet) — optional: wikiTaTa works without it; self-heal is skipped."
    dim "Later: git clone git@github.com:wikiTaTa/wikitata.git ~/git/wikitata, then re-run this installer"
  fi
fi
log_local "stage5" "repo" "$([ -d "$WT_REPO_DIR/.git" ] && echo cloned || echo skipped)"

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 6 — Credential Storage
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Credential Storage" \
  "Storing your API tokens securely (keyring or encrypted config)"

WT_SECRETS_FILE="$WT_CONFIG_DIR/secrets"
CRED_BACKEND=""

# Prefer system keyring (GNOME/KDE) over file
if has secret-tool 2>/dev/null; then
  CRED_BACKEND="secret-tool"
  info "Using GNOME Keyring (secret-tool)"
  ok "Backend: system keyring"
elif has kwallet-query 2>/dev/null; then
  CRED_BACKEND="kwallet"
  info "Using KWallet"
  ok "Backend: KWallet"
else
  CRED_BACKEND="encrypted-file"
  warn "No system keyring found — using encrypted config file at $WT_SECRETS_FILE"
  info "(Install libsecret-tools or gnome-keyring for stronger storage)"
fi

# Store device_id in chosen backend (used by self-heal poller and clawd to identify this machine)
store_secret() {
  local name="$1" value="$2"
  case "$CRED_BACKEND" in
    secret-tool)
      printf '%s' "$value" | secret-tool store --label="wikiTaTa:$name" service wikitata key "$name" 2>/dev/null \
        && ok "Stored $name in GNOME Keyring" \
        || { warn "Keyring store failed for $name — falling back to encrypted file"; CRED_BACKEND="encrypted-file"; store_secret "$name" "$value"; }
      ;;
    encrypted-file)
      touch "$WT_SECRETS_FILE"; chmod 600 "$WT_SECRETS_FILE"
      # DPAPI-equivalent: encrypt with user's own key derived from machine+uid
      local salt="wikitata-$(id -u)-$(hostname)"
      local encrypted
      encrypted=$(printf '%s' "$value" | openssl enc -aes-256-cbc -pbkdf2 -pass "pass:$salt" -base64 2>/dev/null) \
        || { warn "openssl encryption failed — storing as locked file (chmod 600 only)"; encrypted="$value"; }
      printf '%s=%s\n' "$name" "$encrypted" >> "$WT_SECRETS_FILE"
      ok "Stored $name in $WT_SECRETS_FILE (600)"
      ;;
  esac
}

# A brand-new account has no device id yet (stage 0): the first Claude session registers this device, so this is the normal path, not a warning.
if [ -n "$WT_DEVICE_ID" ]; then store_secret "WT_DEVICE_ID" "$WT_DEVICE_ID"; else dim "This device is registered at your first Claude session — nothing to store yet"; fi

log_local "stage6" "creds_ok" "backend:$CRED_BACKEND"
wt_svc_upsert "credential:backend" "null" "$CRED_BACKEND" "active" "$WT_SECRETS_FILE"

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 7 — Claude MCP Registration
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Connect Claude to wikiTaTa" \
  "Hosted wikiTaTa MCP + golden bundle (CLAUDE.md, hooks, skills)"

# ONE step for macOS and Linux (S1253, task 81e3f575): wt-connect.sh registers the hosted MCP — and SKIPS
# `claude mcp add` when your Claude account already has the claude.ai wikiTaTa connector (card 9f04ed77 §0) — then
# installs the golden bundle (the one seed, install-golden-bootstrap.mjs) and turns guard enforcement on.
WT_BASE="${WT_BASE:-https://start.wikitata.com}"
WT_CONNECT="$WT_CONFIG_DIR/wt-connect.sh"
# What is here now, written down once before the rules go in, so that `onboard-linux.sh --remove` can bring it back.
WT_OUT="$HOME/.local/share/wikitata/take-out.mjs"; mkdir -p "$(dirname "$WT_OUT")"
retry 3 5 curl -fsSL --max-time 30 "$WT_BASE/wt-take-out.mjs" -o "$WT_OUT" 2>/dev/null || die "wikiTaTa's rules and checks could not be downloaded" offline
node "$WT_OUT" before || die "The list of what was on this computer before could not be written" space
if retry 3 5 curl -fsSL --max-time 30 "$WT_BASE/wt-connect.sh" -o "$WT_CONNECT" 2>/dev/null; then
  if WT_BASE="$WT_BASE" WT_WIZARD=1 bash "$WT_CONNECT" "$WT_USERNAME"; then
    ok "wikiTaTa MCP + golden bundle installed (status=parity)"
    log_local "stage7" "wt_connect" "ok"
  else
    die "wikiTaTa's rules and checks are not complete (see the FAIL lines above)" "$(online)"
  fi
else
  die "wikiTaTa's rules and checks could not be downloaded" offline
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 8 — Port Discovery & Service Registration
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Port Discovery" \
  "Finding free ports for local services — stored in your wikiTaTa config"

SPINE_PORT=$(find_free_port 5173 5183)
DEV_PORT=$(find_free_port 3000 3030)

ok "Local spine port:  $SPINE_PORT"
ok "Dev server port:   $DEV_PORT"

# Write discovered ports to config file
WT_PORT_FILE="$WT_CONFIG_DIR/ports.json"
printf '{"spine":%d,"dev":%d,"discovered_at":"%s","platform":"%s"}\n' \
  "$SPINE_PORT" "$DEV_PORT" \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PLATFORM" > "$WT_PORT_FILE"
ok "Port config written to $WT_PORT_FILE"

# Write to DB
wt_svc_upsert "local:spine" "$SPINE_PORT" "$WT_REPO_DIR" "active" "sveltekit-dev"
wt_svc_upsert "local:dev" "$DEV_PORT" "$WT_REPO_DIR" "active" "dev-server"

log_local "stage8" "ports_ok" "spine:$SPINE_PORT dev:$DEV_PORT"

# Device already registered in user_devices by activate Edge Function at Stage 0.
if [ -n "$WT_DEVICE_ID" ]; then
  ok "Device ID: ${WT_DEVICE_ID} (registered during activation)"
  log_local "stage8" "device_confirmed" "id:${WT_DEVICE_ID}"
else
  info "Device ID: assigned in your first Claude session"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 9 — Live Validation
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Live Validation" \
  "Confirming Node, Claude, and the wikiTaTa MCP are wired"

VALIDATION_ERRORS=0

node -e "console.log('ok')" 2>/dev/null | grep -q ok \
  && ok "Node.js runtime: ok" \
  || { fail "Node.js runtime check failed"; VALIDATION_ERRORS=$((VALIDATION_ERRORS + 1)); }

has claude \
  && ok "Claude Code CLI: ok" \
  || { fail "Claude Code CLI not found"; VALIDATION_ERRORS=$((VALIDATION_ERRORS + 1)); }

if claude mcp get wikitata 2>/dev/null | grep -q "https://mcp.wikitata.com/mcp"; then
  ok "wikiTaTa MCP: registered (user scope, HTTPS)"
elif claude mcp list 2>/dev/null | grep -qE '^claude\.ai [^:]+: https://mcp\.wikitata\.com/mcp'; then
  ok "wikiTaTa MCP: from your claude.ai connector"
else
  fail "wikiTaTa MCP not registered"; VALIDATION_ERRORS=$((VALIDATION_ERRORS + 1))
fi

if [ "$VALIDATION_ERRORS" -eq 0 ]; then
  log_local "stage9" "validation_pass" "all_ok"
  wt_svc_upsert "onboard:status" "null" "$WT_CONFIG_DIR" "active" "linux_complete"
else
  log_local "stage9" "validation_fail" "errors:$VALIDATION_ERRORS"
  warn "$VALIDATION_ERRORS validation check(s) failed — see errors above"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 9.5 — Self-Heal Handshake (card ce413352 — config-server handshake)
# Installs the per-machine self-heal poller (user-level systemd), generates the
# device token (plaintext NEVER leaves this machine; only its sha256 registers),
# and submits the first boot-audit so the machine is remotely diagnosable from
# first boot. Best-effort: a failure here warns + logs, never blocks onboarding.
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Self-Heal Handshake" \
  "Registering this machine for remote diagnostics + allowlisted self-repair"

SELFHEAL_OK=1
SELFHEAL_DIR="$WT_REPO_DIR/tools/self-heal"
SELFHEAL_CFG="$WT_CONFIG_DIR/selfheal.json"
# SELFHEAL_TOKEN_FILE was generated at Stage 0; hash was registered with activate EF.

if [ -z "$WT_DEVICE_ID" ]; then
  warn "Self-heal handshake skipped (no device id) — re-run after activation"
  log_local "stage9.5" "skipped" "no_device_id"
  SELFHEAL_OK=0
elif [ ! -f "$SELFHEAL_DIR/poller.js" ]; then
  warn "Self-heal handshake skipped (tools/self-heal missing in repo checkout)"
  log_local "stage9.5" "skipped" "no_selfheal_dir"
  SELFHEAL_OK=0
fi

if [ "$SELFHEAL_OK" -eq 1 ]; then
  # Device token was generated at Stage 0 (SELFHEAL_TOKEN_FILE); hash registered by activate EF.
  ok "Device token: ${SELFHEAL_TOKEN_FILE} (hash registered at activation)"

  # Config (token_file override — user-level install, no /etc access).
  printf '{\n  "device_id": "%s",\n  "supabase_url": "%s",\n  "anon_key": "%s",\n  "token_file": "%s",\n  "poll_seconds": 30,\n  "burst_seconds": 5,\n  "units": {},\n  "repos": ["%s"],\n  "expected_keychain_keys": ["%s"]\n}\n' \
    "$WT_DEVICE_ID" "$WT_TENANT_URL" "$WT_TENANT_KEY" "$SELFHEAL_TOKEN_FILE" "$WT_REPO_DIR" "$SELFHEAL_TOKEN_FILE" > "$SELFHEAL_CFG"
  if node -e "JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))" "$SELFHEAL_CFG" 2>/dev/null; then
    ok "Self-heal config written ($SELFHEAL_CFG)"
    log_local "stage9.5" "config_ok" "$SELFHEAL_CFG"
  else
    warn "Self-heal config invalid — handshake aborted"
    log_local "stage9.5" "config_fail" "$SELFHEAL_CFG"
    SELFHEAL_OK=0
  fi
fi

if [ "$SELFHEAL_OK" -eq 1 ]; then
  # 4) systemd USER unit (no root needed) + linger so it survives logout.
  SYSTEMD_USER_DIR="$HOME/.config/systemd/user"
  mkdir -p "$SYSTEMD_USER_DIR"
  NODE_BIN_SH=$(command -v node)
  printf '[Unit]\nDescription=wikiTaTa self-heal poller (card ce413352)\nAfter=network-online.target\n\n[Service]\nType=simple\nEnvironment=WT_SELFHEAL_CONFIG=%s\nExecStart=%s %s/poller.js\nRestart=always\nRestartSec=5\n\n[Install]\nWantedBy=default.target\n' \
    "$SELFHEAL_CFG" "$NODE_BIN_SH" "$SELFHEAL_DIR" > "$SYSTEMD_USER_DIR/wt-selfheal.service"
  if systemctl --user daemon-reload 2>/dev/null && systemctl --user enable --now wt-selfheal.service 2>/dev/null; then
    ok "Self-heal poller running (systemd --user wt-selfheal.service)"
    loginctl enable-linger "$USER" 2>/dev/null \
      && ok "Linger enabled — poller survives logout" \
      || warn "Could not enable linger — poller runs only while you are logged in"
    log_local "stage9.5" "poller_ok" "systemd-user"
    wt_svc_upsert "selfheal:poller" "null" "$SELFHEAL_DIR/poller.js" "active" "systemd-user"
  else
    warn "systemd --user unavailable — poller not started (container/WSL without user bus?)"
    log_local "stage9.5" "poller_fail" "no_systemd_user"
    SELFHEAL_OK=0
  fi
fi

if [ "$SELFHEAL_OK" -eq 1 ]; then
  # 5) First boot-audit → the machine's full config snapshot lands server-side.
  if WT_SELFHEAL_CONFIG="$SELFHEAL_CFG" node "$SELFHEAL_DIR/boot-audit.js" --trigger install >/dev/null 2>&1; then
    ok "Boot config-audit submitted — machine is remotely diagnosable"
    log_local "stage9.5" "audit_ok" "install"
  else
    warn "Boot audit failed (poller will retry at startup)"
    log_local "stage9.5" "audit_fail" "install"
  fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 10 — MCP-Verified Handshake (ONBOARD-M6, task f8c367c2, north-star 8c047748 §5)
# Final gate: ask the LIVE MCP server (mcp.wikitata.com) to confirm this exact
# (user, device) pair resolves to a real wikiTaTa account with a usable config,
# and report platform health. The verdict prints HERE, before the terminal is
# done — a hard failure (server unreachable / device unknown / account missing)
# exits non-zero immediately so nothing pretends the install worked. A device the exchange could not register yet
# (a brand-new account) is PENDING, not failed: the first Claude session registers it (S1253).
# ═══════════════════════════════════════════════════════════════════════════════
step_header "MCP-Verified Handshake" \
  "Confirming Claude can see your wikiTaTa account — live, end-to-end"

WT_MCP_BASE="${WT_MCP_BASE:-https://mcp.wikitata.com}"

VERDICT_LINE=""
if [ -z "$WT_DEVICE_ID" ]; then
  # Not a failure: MCP + golden bundle were checked above (stage 9 / wt-connect.sh). The device-scoped handshake runs
  # once this device is registered, which the first Claude session does.
  log_local "stage10" "verify_pending" "device_registers_first_session"
  VERDICT_LINE="⏳ Device check pending — this machine registers with wikiTaTa in your first Claude session."
  blank
  printf "  ${Y}${BD}%s${RST}\n" "$VERDICT_LINE"
else

VERIFY_URL="${WT_MCP_BASE}/health/first-connect?user=$(node -p 'encodeURIComponent(process.argv[1])' "$WT_USERNAME")&device=${WT_DEVICE_ID}"
VERIFY_RESP=""
info "Contacting ${WT_MCP_BASE} ..."
# NOTE: curl WITHOUT -f — a 404 verdict (device not recognized) carries its
# remedy in the JSON body, which we want to read, not discard.
_v=1
while [ "$_v" -le 3 ]; do
  VERIFY_RESP=$(curl -s --max-time 15 "$VERIFY_URL" 2>/dev/null) || VERIFY_RESP=""
  [ -n "$VERIFY_RESP" ] && break
  [ "$_v" -lt 3 ] && { warn "Handshake attempt $_v/3 failed — retrying in 3s..."; sleep 3; }
  _v=$((_v + 1))
done

if [ -z "$VERIFY_RESP" ]; then
  log_local "stage10" "verify_unreachable" "$WT_MCP_BASE"
  die "wikiTaTa could not be reached for the last check" offline
fi

if printf '%s' "$VERIFY_RESP" | grep -q '"ok":true'; then
  PROBES_GREEN=$(printf '%s' "$VERIFY_RESP" | grep -oE '"probes_green":[0-9]+' | grep -oE '[0-9]+' | head -1 || true)
  PROBES_TOTAL=$(printf '%s' "$VERIFY_RESP" | grep -oE '"probes_total":[0-9]+' | grep -oE '[0-9]+' | head -1 || true)
  PROBES_MSG="health probes not reported"
  [ -n "${PROBES_GREEN:-}" ] && [ -n "${PROBES_TOTAL:-}" ] && PROBES_MSG="${PROBES_GREEN}/${PROBES_TOTAL} health probes green"
  blank
  VERDICT_LINE="✅ VERIFIED — Claude can see your wikiTaTa account ($WT_USERNAME): config OK, $PROBES_MSG."
  printf "  ${G}${BD}%s${RST}\n" "$VERDICT_LINE"
  log_local "stage10" "verify_pass" "probes:${PROBES_GREEN:-?}/${PROBES_TOTAL:-?}"
  wt_svc_upsert "onboard:verified" "null" "$WT_MCP_BASE" "active" "first-connect-handshake"
else
  VERIFY_ERR=$(printf '%s' "$VERIFY_RESP" | grep -oE '"error":"[^"]+"' | head -1 | cut -d'"' -f4)
  VERIFY_REMEDY=$(printf '%s' "$VERIFY_RESP" | grep -oE '"remedy":"[^"]+"' | head -1 | cut -d'"' -f4)
  log_local "stage10" "verify_fail" "${VERIFY_ERR:-unknown_error}"
  blank
  fail "NOT VERIFIED — failed gate: ${VERIFY_ERR:-unknown_error}"
  die "The last check said: ${VERIFY_REMEDY:-${VERIFY_ERR:-unknown error}}" server
fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STAGE 11 — Final Report
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Complete" \
  "wikiTaTa is set up on this Linux machine"

blank
if [ "$ERRORS" -eq 0 ] && [ "$VALIDATION_ERRORS" -eq 0 ] && [ -z "$WT_DEVICE_ID" ]; then
  printf "  ${G}${BD}✓ PASS — Everything installed; the device check finishes in your first Claude session.${RST}\n"
elif [ "$ERRORS" -eq 0 ] && [ "$VALIDATION_ERRORS" -eq 0 ]; then
  printf "  ${G}${BD}✓ PASS — Everything installed and verified.${RST}\n"
else
  printf "  ${Y}${BD}⚠ DONE with %d error(s) — see above.${RST}\n" "$((ERRORS + VALIDATION_ERRORS))"
fi
blank
# Re-print the handshake verdict — step_header cleared the screen, and this
# line is the one that must survive until the user reads it (ONBOARD-M6).
printf "  ${BD}%s${RST}\n" "$VERDICT_LINE"
# THE SYSTEM CHECK (S1253, task 1919887b) — the same one audit as macOS (wt-seat-verify.mjs): Claude Code, the
# wikiTaTa connection, the starter kit, sign-in and every safety check, sent to your wikiTaTa account (the Welcome
# card's "System check" step) and printed as ONE plain page with the closing steps.
WT_VERIFY="$WT_CONFIG_DIR/wt-seat-verify.mjs"
if retry 3 5 curl -fsSL --max-time 30 "$WT_BASE/wt-seat-verify.mjs" -o "$WT_VERIFY" 2>/dev/null; then
  if node "$WT_VERIFY" --user "$WT_USERNAME" --submit --wizard --out "$WT_CONFIG_DIR/seat-audit-last.json"; then
    log_local "stage11" "system_check" "pass"
  else
    log_local "stage11" "system_check" "fail"
  fi
else
  warn "Could not download the system check — run later: curl -fsSL $WT_BASE/wt-seat-verify.mjs -o $WT_VERIFY && node $WT_VERIFY --submit --wizard"
  log_local "stage11" "system_check" "fetch_fail"
  printf "  ${BD}Last step:${RST}\n"
  printf "    1. ${Y}${BD}If the Claude app is open, quit it completely and open it again${RST}\n"
  printf "       (Using Claude Code? Open a new terminal and type: ${C}${BD}claude${RST})\n"
  printf "    2. Then say:  ${C}${BD}Hello. Start session.${RST}\n"
  blank
fi
dim "All install events logged to $WT_LOCAL_LOG"
[ -n "$WT_DEVICE_ID" ] && dim "Device registered in wikiTaTa — visible in Settings → Devices"
blank
)

tries=0
while :; do
  : >"$WT_STEP"; why=""; step=""; detail=""
  trap ':' INT   # Ctrl-C ends the step, not the question after it
  wt_try; rc=$?; trap - INT
  [ $rc -eq 0 ] && exit 0
  tries=$((tries + 1)); how=failed; { read -r why; read -r step; read -r detail; } <"$WT_STEP" || true
  [ "$why" = cancelled ] && how=cancelled
  printf '\n  Not done: %s\n' "${step:-the set-up}" >&2
  if [ "$why" = signed-out ]; then
    printf '  The sign-in of this run is no longer valid. What is done stays done.\n  Open https://my.wikitata.com/setup and run the new line there. It goes on from this step.\n' >&2; exit 1
  fi
  printf '  %s\n' "$(wt_why "${why:-unknown}")" >&2
  wt_again "${step:-the set-up}" "${why:-unknown}" "$detail" "$tries" "$how" || {
    printf '\n  Stopped at: %s. What is done stays done.\n  To go on later: open https://my.wikitata.com/setup and run the line there. It goes on from this step.\n' "${step:-the set-up}" >&2; exit 1; }
done
