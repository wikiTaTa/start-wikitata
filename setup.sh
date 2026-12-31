#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════════════
# wikiTaTa — Developer Setup
# One script. Checks everything. Installs what's missing. Configures Claude.
# ═══════════════════════════════════════════════════════════════════════════════

set -uo pipefail

# ── Accept username as argument (pre-filled from web page) ───────────────────
# S1216: keep a username the /i/<code> shim EXPORTED. This line used to be "${1:-}", which wiped the shim's
# WT_USERNAME, so every signed-in one-liner fell into the "no username → open the browser" exit below.
[ "${1:-}" = "--step" ] || WT_USERNAME="${1:-${WT_USERNAME:-}}"
export -n WT_JWT 2>/dev/null || true   # the sign-in stays in this shell: no program we start gets it in its environment

# ── Linux → the ONE Linux installer (S1253, task 81e3f575; One Instance Law) ──
# /i/<code> serves this script to Mac AND Linux. Everything below is macOS (Xcode, Homebrew, keychain, launchd), so
# on Linux this run hands off to onboard-linux.sh, which keeps the username and the WT_JWT / WT_SB_ANON_KEY the
# /i/<code> shim exported.
if [ "$(uname -s)" = "Linux" ]; then
  export WT_USERNAME
  # Fetched before it is started: an empty answer used to end the run without a word, with the setup code already used.
  until WT_LINUX="$(curl -fsSL --max-time 60 "${WT_BASE:-https://start.wikitata.com}/onboard-linux.sh")" && [ -n "$WT_LINUX" ]; do
    printf '\n  The next part could not be downloaded. Check the internet connection.\n  Press Enter to try again, q to stop: '
    read -r _k </dev/tty || exit 1; [ "$_k" = q ] && exit 1
  done
  # The sign-in goes in front of the script text, not into the environment.
  exec bash <(printf "WT_JWT='%s'\n" "${WT_JWT:-}"; printf '%s\n' "$WT_LINUX")
fi

# ── Colors + Symbols ─────────────────────────────────────────────────────────

R='\033[0;31m'; G='\033[0;32m'; Y='\033[0;33m'; B='\033[0;34m'
C='\033[0;36m'; D='\033[2m'; BD='\033[1m'; RST='\033[0m'
OK="${G}✓${RST}"
FAIL="${R}✗${RST}"
WARN="${Y}⚠${RST}"
ARROW="${C}→${RST}"
BAR="${D}═══════════════════════════════════════════════════════════════${RST}"

STEP=0
TOTAL=12
ERRORS=0
SKIPPED=0

# ── Helpers ──────────────────────────────────────────────────────────────────

# Y/N consent for anything this script downloads or installs (catMarvin, S1115). Default = no.
ask_yn() {
  local _yn
  printf "  ${Y}${BD}%s${RST} [y/N]: " "$1"
  read -r _yn </dev/tty
  case "$_yn" in y|Y|yes|YES|Yes) return 0 ;; *) return 1 ;; esac
}

step_header() {
  STEP=$((STEP + 1))
  clear
  printf '\n\n\n'
  echo -e "  ${BAR}"
  echo -e "  ${BD}wikiTaTa Developer Setup${RST}                          ${D}step $STEP of $TOTAL${RST}"
  echo -e "  ${BAR}"
  printf '\n'
  echo -e "  ${BD}${C}$1${RST}"
  echo -e "  ${D}$2${RST}"
  printf '\n'
}

ok()    { echo -e "  ${OK}  $1"; }
fail()  { echo -e "  ${FAIL}  $1"; ERRORS=$((ERRORS + 1)); }
warn()  { echo -e "  ${WARN}  $1"; }
info()  { echo -e "  ${ARROW}  $1"; }
dim()   { echo -e "  ${D}$1${RST}"; }
blank() { echo ""; }

wait_for_enter() {
  blank
  echo -e "  ${D}────────────────────────────────────────────────${RST}"
  read -p "  Press Enter to continue... " _unused
}

has() { command -v "$1" >/dev/null 2>&1; }

# ── Seat sign-in (S1216, tasks af10e2bc / f2b13ddf) ─────────────────────────────
# When the /i/<code> shim from my.wikitata.com/setup provided a lobby JWT (WT_JWT — the WorkOS sign-in), ONE activate
# exchange registers the device + self-heal hash and returns this seat's CACP token. The token goes straight into the
# login keychain as WT_CACP_TOKEN — the item every golden hook reads (it used to land under `wikitata-cacp`, which no
# hook reads, so the seat looked tokenless). It is written with `security -i` fed on STDIN (printf is a shell builtin),
# so it is never in any process's argv. The golden bootstrap then pulls the rest of this seat's secrets with it.
SEAT_WHY=server; SH_HASH=""; WT_DEVICE_ID=""; DEV_REGISTERED="false"; SH_REGISTERED="false"
wt_activate_seat() {
  if ! /usr/bin/security find-generic-password -a "$USER" -s wt-selfheal-token >/dev/null 2>&1; then
    printf 'add-generic-password -U -a "%s" -s wt-selfheal-token -w "%s"\n' "$USER" "$(openssl rand -hex 32)" \
      | /usr/bin/security -i >/dev/null 2>&1 && ok "Self-heal device token created (login keychain)" \
      || warn "Keychain write failed — self-heal token pending"
  fi
  local tok
  tok="$(/usr/bin/security find-generic-password -a "$USER" -s wt-selfheal-token -w 2>/dev/null || true)"
  [ -n "$tok" ] && SH_HASH=$(printf '%s' "$tok" | shasum -a 256 | cut -d' ' -f1)
  tok=""
  if [ -z "${WT_JWT:-}" ]; then
    if /usr/bin/security find-generic-password -a "$USER" -s WT_CACP_TOKEN >/dev/null 2>&1; then
      ok "Seat token already in the keychain (WT_CACP_TOKEN)"
    else
      warn "No sign-in token in this run — start from https://my.wikitata.com/setup to sign in, and this seat gets its token automatically"
    fi
    return 0
  fi
  local payload resp cacp
  payload=$(printf '%s\n%s\n%s\n' "$WT_JWT" "$WT_USERNAME" "$SH_HASH" | python3 -c '
import json, socket, sys
jwt, user, sh = (sys.stdin.read().split("\n") + ["", "", ""])[:3]
print(json.dumps({
  "mode": "setup",
  "jwt": jwt,
  "username": user,
  "selfheal_token_hash": sh,
  "hostname": socket.gethostname(),
  "platform": "darwin",
  "device_label": socket.gethostname().split(".")[0],
}))' 2>/dev/null)
  resp=$(printf '%s' "$payload" | curl -s --max-time 25 -w '\n%{http_code}' \
    -X POST "https://onoujmfhlrhvcqzjniei.supabase.co/functions/v1/activate" \
    -H "Content-Type: application/json" --data-binary @- 2>/dev/null || true)
  payload=""; case "${resp##*$'\n'}" in 2??) resp="${resp%$'\n'*}" ;; 401|403) resp=""; SEAT_WHY=signed-out ;; ''|000) resp=""; SEAT_WHY=offline ;; *) resp="" ;; esac
  if [ -z "$resp" ]; then
    warn "Activation exchange unreachable — re-run setup from https://my.wikitata.com/setup to finish signing this seat in"
    return 0
  fi
  WT_DEVICE_ID=$(printf '%s' "$resp" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("device_id") or "")' 2>/dev/null || echo "")
  DEV_REGISTERED=$(printf '%s' "$resp" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("true" if d.get("device_registered") else "false")' 2>/dev/null || echo "false")
  SH_REGISTERED=$(printf '%s' "$resp" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("true" if d.get("selfheal_registered") else "false")' 2>/dev/null || echo "false")
  cacp=$(printf '%s' "$resp" | python3 -c 'import sys,json,re;t=json.load(sys.stdin).get("cacp_token") or "";print(t if re.fullmatch(r"[0-9a-f]{32,128}",t) else "")' 2>/dev/null || echo "")
  resp=""
  if [ -n "$cacp" ]; then
    printf 'add-generic-password -U -a "%s" -s WT_CACP_TOKEN -l "wikiTaTa seat token" -w "%s"\n' "$USER" "$cacp" \
      | /usr/bin/security -i >/dev/null 2>&1 \
      && /usr/bin/security find-generic-password -a "$USER" -s WT_CACP_TOKEN >/dev/null 2>&1 \
      && ok "Seat token stored (login keychain: WT_CACP_TOKEN)" \
      || warn "Seat token keychain write failed — re-run setup from https://my.wikitata.com/setup"
  else
    warn "Seat token not delivered by the activation exchange — re-run setup from https://my.wikitata.com/setup"
  fi
  cacp=""
  [ "$DEV_REGISTERED" = "true" ] && ok "Device registered with wikiTaTa ($WT_DEVICE_ID)"
  [ "$SH_REGISTERED" = "true" ] && ok "Self-heal token hash registered server-side"
  return 0
}
# ═══════════════════════════════════════════════════════════════════════════════
# APP MODE: the wikiTaTa app runs this same installer, one step per call, and draws the result.
#   bash setup.sh --step look|claude|tools|login|connect|hello|remove
# It asks nothing, clears nothing and needs no administrator password. Answers are `wt:key=value` lines on stdout;
# everything else goes to the log. `wt:state=ok|failed|cancelled`, and `wt:why=` one of the app's step-help reasons
# (offline, server, signed-out, changed, refused, space, permission, cancelled, unknown).
# `connect` reads the sign-in from STDIN (line 1 the token, line 2 the username): never argv, never the environment.
# What a step adds is written to $WT_ADDED, so `remove` takes out what we put there and nothing else.
# ═══════════════════════════════════════════════════════════════════════════════
WT_HOME="$HOME/.local/share/wikitata"; WT_ADDED="$WT_HOME/added"
WT_NODE_V=24.24.0; WT_JQ_V=1.8.1
WT_BIN="$HOME/.local/bin"
WT_PATH_MARK='# added by wikiTaTa: finds Claude Code'
say_app()  { printf 'wt:%s=%s\n' "$1" "$2" >&3; }
app_ok()   { say_app state ok; exit 0; }
app_no()   { say_app why "$1"; say_app detail "${2:-}"; if [ "$1" = cancelled ]; then say_app state cancelled; exit 3; fi; say_app state failed; exit 1; }
added()    { mkdir -p "$WT_ADDED"; [ -f "$WT_ADDED/$1" ] || printf '%s\n' "${2:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}" > "$WT_ADDED/$1"; }
cpu()      { if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then echo arm64; else echo x64; fi; }
apple_tools() { xcode-select -p >/dev/null 2>&1; }
# Installed to the end, not only their folder: git and python3 start. Called by their full path, because /usr/bin/git opens Apple's window.
apple_ready() { apple_tools && "$(xcode-select -p)/usr/bin/git" --version >/dev/null 2>&1 && "$(xcode-select -p)/usr/bin/python3" --version >/dev/null 2>&1; }
node_ok()  { command -v node >/dev/null 2>&1 && [ "$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)" -ge 20 ]; }
claude_ok() { command -v claude >/dev/null 2>&1 && claude --version >/dev/null 2>&1; }
signed_in() { claude auth status 2>/dev/null </dev/null | grep -q '"loggedIn": *true'; }
seat_user() { cat "$HOME/.claude/hooks/.cacp-user" 2>/dev/null; }
rules_ok() { [ -s "$HOME/.claude/CLAUDE.md" ] && [ -s "$HOME/.claude/hooks/.cacp-user" ] && grep -q wt-golden-bootstrap "$HOME/.claude/settings.json" 2>/dev/null; }
# get <url> <file> <sha256>: curl's own exit code says which reason it was.
get() {
  local rc=0; curl -fsSL --retry 2 --connect-timeout 15 --max-time 600 -o "$2" "$1" || rc=$?
  case $rc in 0) ;; 5|6|7|28|35|52|56) app_no offline "curl $rc" ;; 18) app_no changed "curl $rc" ;; 23) app_no space "curl $rc" ;; *) app_no server "curl $rc" ;; esac
  [ -z "${3:-}" ] || [ "$(shasum -a 256 "$2" | cut -d' ' -f1)" = "$3" ] || app_no changed "checksum"
}
app_step() {
  local t sum c con i
  mkdir -p "$HOME/Library/Logs/wikiTaTa"; exec 3>&1 >>"$HOME/Library/Logs/wikiTaTa/add-computer.log" 2>&1
  echo "── $(date '+%Y-%m-%d %I:%M:%S %p %Z') step $1"
  export PATH="$WT_BIN:$PATH"
  t="$(mktemp -d "${TMPDIR:-/tmp}/wt-app.XXXXXX")" || app_no space "mktemp"
  trap 'rm -rf "'"$t"'"' EXIT; trap 'say_app state cancelled; exit 3' INT TERM
  case "$1" in
    look)
      apple_tools && say_app apple yes || say_app apple no
      node_ok && say_app node yes || say_app node no
      if claude_ok; then say_app claude "$(claude --version | cut -d' ' -f1)"; signed_in && say_app login yes || say_app login no; else say_app claude no; say_app login no; fi
      rules_ok && say_app rules yes || say_app rules no
      say_app user "$(seat_user)"
      for i in "$WT_ADDED"/*; do [ -f "$i" ] && say_app "added.$(basename "$i")" "$(cat "$i")"; done
      app_ok ;;
    tools)
      mkdir -p "$WT_HOME" "$WT_BIN" || app_no permission "$WT_HOME"
      if ! node_ok; then
        c="$(cpu)"; [ "$c" = arm64 ] && sum=a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14 || sum=584e8ea7a28ae61bd74d550c23883026b6febf7c0def35588a0ff62128875272
        get "${WT_NODE_FROM:-https://nodejs.org/dist}/v$WT_NODE_V/node-v$WT_NODE_V-darwin-$c.tar.gz" "$t/node.tgz" "$sum"
        mkdir "$t/node" && tar -xzf "$t/node.tgz" -C "$t/node" --strip-components 1 || app_no space "node"
        rm -rf "$WT_HOME/node" && mv "$t/node" "$WT_HOME/node" && ln -sf "$WT_HOME/node/bin/node" "$WT_BIN/node" || app_no permission "node"
        added node
        node_ok || app_no unknown "node does not start"
      fi
      if ! command -v jq >/dev/null 2>&1; then
        [ "$(cpu)" = arm64 ] && { c=arm64; sum=a9fe3ea2f86dfc72f6728417521ec9067b343277152b114f4e98d8cb0e263603; } || { c=amd64; sum=e80dbe0d2a2597e3c11c404f03337b981d74b4a8504b70586c354b7697a7c27f; }
        get "https://github.com/jqlang/jq/releases/download/jq-$WT_JQ_V/jq-macos-$c" "$t/jq" "$sum"
        chmod 755 "$t/jq" && mv "$t/jq" "$WT_BIN/jq" || app_no permission "jq"
        added jq
      fi
      if ! apple_tools; then
        say_app ask apple        # Apple's own window opens now; the person answers it there
        xcode-select --install || true
        sleep 3; i=""; con=0
        # Measured Dec 30 2026 on macOS 14: these files appear when the person has agreed, and are gone when the install has ended. Between
        # the two nobody has to press anything, so `ask` is taken back. git starts some seconds before the end; `con` is for files left behind.
        until apple_ready && { ! ls /Library/Updates/*/CLTools_* || [ "$con" -ge 60 ]; }; do
          [ -z "$i" ] && ls /Library/Updates/*/CLTools_* && { i=1; say_app ask ""; }
          apple_ready && con=$((con + 1))
          pgrep -f 'Install Command Line Developer Tools.app' >/dev/null || { sleep 3; apple_ready || app_no cancelled "Apple's window was closed"; }
          sleep 2
        done
        sleep 2; pkill -9 -f 'Install Command Line Developer Tools.app'   # only "The software was installed" is left in it
        added apple-tools
      fi
      app_ok ;;
    claude)
      if ! claude_ok; then
        get https://claude.ai/install.sh "$t/install.sh"
        bash "$t/install.sh" </dev/null || { curl -fsS --max-time 15 -o /dev/null https://downloads.claude.ai/claude-code-releases/latest && app_no unknown "Anthropic's installer" || app_no offline "Anthropic's installer"; }
        added claude
        # Anthropic's own signature, or it is not used.
        codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "Q6L2SF6YDW"' "$(readlink -f "$WT_BIN/claude")" || app_no refused "signature"
        claude_ok || app_no unknown "claude does not start"
      fi
      if ! env -i HOME="$HOME" USER="$USER" TERM=dumb /bin/zsh -lic 'command -v claude' </dev/null 2>/dev/null | grep -q /claude; then
        [ -e "$HOME/.zshrc" ] && c=kept || c=new
        printf '\nexport PATH="$HOME/.local/bin:$PATH" %s\n' "$WT_PATH_MARK" >> "$HOME/.zshrc" && added path "$c"
      fi
      say_app claude "$(claude --version | cut -d' ' -f1)"
      app_ok ;;
    login)
      claude_ok || app_no unknown "no claude"
      if ! signed_in; then
        say_app ask claude       # Claude's page opens in the browser
        claude auth login --claudeai </dev/null || true
        signed_in || app_no cancelled "not signed in to Claude"
      fi
      app_ok ;;
    connect)
      IFS= read -r WT_JWT || true; IFS= read -r WT_USERNAME || true
      [[ "$WT_USERNAME" =~ ^[a-z0-9.@_+-]+$ && "$WT_JWT" =~ ^[A-Za-z0-9._-]*$ ]] || app_no signed-out "no sign-in"
      # Without a sign-in only a Mac that has its seat token already goes on.
      [ -n "$WT_JWT" ] || /usr/bin/security find-generic-password -a "$USER" -s WT_CACP_TOKEN >/dev/null 2>&1 || app_no signed-out "no sign-in"
      signed_in || app_no signed-out "claude"      # before wt-connect.sh: it looks for the wikiTaTa connection of the Claude account
      # What is here now, written down once before the first change, so that `remove` can bring it back.
      get "${WT_BASE:-https://start.wikitata.com}/wt-take-out.mjs" "$WT_HOME/take-out.mjs"
      node "$WT_HOME/take-out.mjs" before || app_no space "the list of what was here"
      wt_activate_seat </dev/null; WT_JWT=""
      /usr/bin/security find-generic-password -a "$USER" -s WT_CACP_TOKEN >/dev/null 2>&1 || app_no "$SEAT_WHY" "seat sign-in"
      [ "$DEV_REGISTERED" = true ] && say_app device "$WT_DEVICE_ID"; [ "$SH_REGISTERED" = true ] && say_app selfheal yes
      added rules
      get "${WT_BASE:-https://start.wikitata.com}/wt-connect.sh" "$t/wt-connect.sh"
      WT_WIZARD=1 bash "$t/wt-connect.sh" "$WT_USERNAME" </dev/null || app_no unknown "wt-connect"
      if ! claude mcp list </dev/null 2>/dev/null | grep -F 'https://mcp.wikitata.com/mcp' | grep -q Connected; then
        say_app ask wikitata     # no wikiTaTa in this Claude account yet: its sign-in opens in the browser
        claude mcp login wikitata </dev/null || app_no cancelled "wikiTaTa sign-in for Claude Code"
      fi
      app_ok ;;
    hello)
      # The tool's full name depends on how wikiTaTa is connected: the account's connector, or our own entry.
      con="$(claude mcp list </dev/null 2>/dev/null | sed -n 's/^claude\.ai \(.*\): https:\/\/mcp\.wikitata\.com\/mcp.*/claude_ai_\1/p' | head -1 | tr -c 'A-Za-z0-9_\n-' _)"
      cd "$HOME" && claude -p 'Hello. Please start wikiTaTa, and wait for it if it is still connecting. Then greet me in two or three short, friendly sentences: that Claude and wikiTaTa work together on this computer now, and one thing I could ask you first. I just set this up and cannot answer here, so ask me nothing, run no further checks, and leave out everything technical.' --output-format stream-json --verbose --allowedTools "mcp__${con:-wikitata}__wt_session_start" </dev/null >"$t/hello" || app_no unknown "claude -p"
      node -e '
        const L=require("fs").readFileSync(process.argv[1],"utf8").split("\n").filter(Boolean).map(l=>{try{return JSON.parse(l)}catch{return {}}});
        const ids=new Set(), parts=m=>Array.isArray(m?.message?.content)?m.message.content:[];
        for(const m of L) for(const p of parts(m)) if(p.type==="tool_use"&&/wt_session_start$/.test(p.name)) ids.add(p.id);
        const back=L.some(m=>parts(m).some(p=>p.type==="tool_result"&&ids.has(p.tool_use_id)&&!p.is_error));
        const end=L.find(m=>m.type==="result"&&!m.is_error);
        if(!back||!end?.result) process.exit(1);
        process.stdout.write("wt:hello="+Buffer.from(end.result).toString("base64")+"\n");' "$t/hello" >&3 || app_no unknown "no answer through wikiTaTa"
      app_ok ;;
    remove)
      [ -d "$WT_ADDED" ] || app_ok
      if [ -f "$WT_ADDED/rules" ] || [ -d "$WT_HOME/before" ]; then
        curl -fsSL --max-time 20 -o "$t/take-out.mjs" "${WT_BASE:-https://start.wikitata.com}/wt-take-out.mjs" && node --check "$t/take-out.mjs" && cp "$t/take-out.mjs" "$WT_HOME/take-out.mjs"   # the newest one; without a connection the one from the set-up
        [ -f "$WT_HOME/take-out.mjs" ] || app_no offline "wt-take-out.mjs"
        i="$(node "$WT_HOME/take-out.mjs" out)" || { con="$(sed -n 's/^wt:why=//p' <<<"$i" | tail -1)"; app_no "${con:-unknown}" "$(sed -n 's/^wt:detail=//p' <<<"$i" | tail -1)"; }
        while IFS= read -r c; do case "$c" in wt:kept=*|wt:copies=*|wt:unsent=*) printf '%s\n' "$c" >&3 ;; esac; done <<<"$i"
        rm -f "$WT_HOME/take-out.mjs"
      fi
      if [ -f "$WT_ADDED/path" ]; then
        # our line and the empty line we put before it; a file that is only there because of us goes too
        if [ -f "$HOME/.zshrc" ]; then
          awk -v m="$WT_PATH_MARK" '{ if (index($0, m)) { held = 0; next } if (held) print ""; held = ($0 == ""); if (!held) print } END { if (held) print "" }' "$HOME/.zshrc" > "$t/zshrc" && cat "$t/zshrc" > "$HOME/.zshrc" || app_no space ".zshrc"
          if [ "$(cat "$WT_ADDED/path")" = new ] && [ ! -s "$HOME/.zshrc" ]; then rm "$HOME/.zshrc"; fi
        fi
        rm "$WT_ADDED/path"
      fi
      if [ -f "$WT_ADDED/claude" ]; then rm -rf "$WT_BIN/claude" "$HOME/.local/share/claude" && rm "$WT_ADDED/claude"; fi
      if [ -f "$WT_ADDED/jq" ]; then rm -f "$WT_BIN/jq" "$WT_ADDED/jq"; fi
      if [ -f "$WT_ADDED/node" ]; then rm -rf "$WT_HOME/node" "$WT_BIN/node" && rm "$WT_ADDED/node"; fi
      rm -f "$WT_ADDED/apple-tools"; rmdir "$WT_ADDED" 2>/dev/null
      app_ok ;;
    *) app_no unknown "no step $1" ;;
  esac
}
if [ "${1:-}" = "--step" ]; then app_step "${2:-}"; fi

# ── Open the landing page if no username provided (gate first) ───────────────
if [ -z "${WT_USERNAME:-}" ] && [ -z "${1:-}" ]; then
  open "https://my.wikitata.com/setup" 2>/dev/null
  printf '\n  Opening the wikiTaTa setup page in your browser. Sign in there; it gives you the line to run here.\n\n'
  exit 0
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TERMINAL MODE: the quiet second way. It runs the SAME steps as the app (app_step above), one after the other, and stops at a step
# that did not work: it says what was not done and why, and goes on from there in the same run (task 6ba010b2). A setup code works
# once, so nothing here ever sends the person back for a new one unless the sign-in itself ran out.
# ═══════════════════════════════════════════════════════════════════════════════
export PATH="$WT_BIN:$PATH"
until WT_AGAIN="$(curl -fsSL --max-time 30 "${WT_BASE:-https://start.wikitata.com}/wt-again.sh")" && [ -n "$WT_AGAIN" ]; do
  printf '\n  This computer could not reach wikiTaTa. Check the internet connection.\n  Press Enter to try again, q to stop: '
  read -r _k </dev/tty || exit 1; [ "$_k" = q ] && exit 1
done
eval "$WT_AGAIN"; WT_AGAIN=""

clear
printf '\n'
echo -e "  ${BAR}"
echo -e "  ${BD}Set up this Mac for Claude Code${RST}"
echo -e "  ${BAR}"
printf '\n'
echo -e "  wikiTaTa does these things, in this order:"
echo -e "    1. Apple's tools for programming, and two small helpers (Node, jq)"
echo -e "    2. Claude Code, from Anthropic"
echo -e "    3. Sign in to Claude, in your browser"
echo -e "    4. wikiTaTa's rules and checks, and the connection to your wikiTaTa"
printf '\n'
echo -e "  ${D}What is already on this Mac is left as it is. None of these steps needs your Mac password.${RST}"
echo -e "  ${D}What was added, and when, is noted in ~/.local/share/wikitata/added${RST}"
printf '\n'
[ "$(wt_ask '  Press Enter to begin, q to stop: ' q)" = q ] && { echo "  Nothing was changed."; exit 0; }

step_app() { # connect gets the sign-in on standard input, like from the app
  if [ "$1" = connect ]; then printf '%s\n%s\n' "${WT_JWT:-}" "$WT_USERNAME" | ( app_step connect ); else ( app_step "$1" </dev/null ); fi
}
# Reads the step's lines while it runs, and says at once when a window waits for the person. The rest goes to the file $1. The step
# itself stays in front: bash lets Ctrl-C reach only that part, never a part it runs behind.
step_lines() {
  local line; trap '' INT
  while IFS= read -r line; do case "$line" in
    wt:ask=apple)    echo -e "  ${ARROW}  ${BD}A window from Apple is open.${RST} It may be behind your other windows."
                     echo "     Press Install there, then agree to Apple's terms if you accept them. Nothing goes on until you answer it." ;;
    wt:ask=claude)   echo -e "  ${ARROW}  ${BD}Claude waits for you in your browser.${RST} Say yes on its page, with your Claude account."
                     echo "     Pressed Decline, or closed the page? Press Ctrl-C here, then Enter: the page opens again." ;;
    wt:ask=)         echo "     Thank you. Apple downloads and installs its tools now. Nothing to press until it is done." ;;
    wt:ask=wikitata) echo -e "  ${ARROW}  ${BD}wikiTaTa waits for you in your browser.${RST} Say yes on its page." ;;
    wt:*) printf '%s\n' "$line" >>"$1" ;;
  esac; done
}
WT_LINES="$(mktemp "${TMPDIR:-/tmp}/wt-step.XXXXXX")" || { echo "  There is no room for temporary files on this Mac."; exit 1; }
trap 'rm -f "$WT_LINES"' EXIT
run_step() { # step, title
  local tries=0 line why detail state how
  STEP=$((STEP + 1)); printf '\n'
  echo -e "  ${BD}$STEP of $TOTAL  $2${RST}"
  while :; do
    why=""; detail=""; state=""
    trap ':' INT   # Ctrl-C ends the step, not the question after it
    : >"$WT_LINES"; step_app "$1" | step_lines "$WT_LINES"; trap - INT
    while IFS= read -r line; do case "$line" in
      wt:why=*) why="${line#wt:why=}" ;; wt:detail=*) detail="${line#wt:detail=}" ;; wt:state=*) state="${line#wt:state=}" ;;
      wt:device=*) WT_DEVICE_ID="${line#wt:device=}"; DEV_REGISTERED=true ;; wt:selfheal=*) SH_REGISTERED=true ;;
    esac; done <"$WT_LINES"
    [ "$state" = ok ] && { ok "Done"; return 0; }
    tries=$((tries + 1)); how=failed; [ "$state" = cancelled ] && { how=cancelled; why=cancelled; }
    echo -e "  ${FAIL}  ${BD}Not done: $2${RST}"
    if [ "$why" = signed-out ]; then
      echo "     The sign-in of this run is no longer valid. What is done stays done."
      echo "     Open https://my.wikitata.com/setup and run the new line there. It goes on from this step."; exit 1
    fi
    echo "     $(wt_why "${why:-unknown}")"
    wt_again "$2" "${why:-unknown}" "$detail" "$tries" "$how" || {
      printf '\n  Stopped at: %s. What is done stays done.\n  To go on later: open https://my.wikitata.com/setup and run the line there. It goes on from this step.\n' "$2"; exit 1; }
  done
}
TOTAL=4
run_step tools   "Apple's tools, Node and jq"
run_step claude  "Claude Code"
run_step login   "Sign in to Claude"
run_step connect "wikiTaTa in Claude Code"
SH_HASH="$(/usr/bin/security find-generic-password -a "$USER" -s wt-selfheal-token -w 2>/dev/null | tr -d '\n' | shasum -a 256 | cut -d' ' -f1)"

# ═══════════════════════════════════════════════════════════════════════════════
# FOR DEVELOPERS OF WIKITATA ITSELF: everything a customer does not need, behind one question. Nothing later depends on it, so a part
# that does not work is said and passed over.
# ═══════════════════════════════════════════════════════════════════════════════
printf '\n'
if ask_yn "Do you work on wikiTaTa itself? Then add the developer tools (GitHub key, our repo, Chrome, Supabase, Vercel, shell set-up)"; then
STEP=0; TOTAL=8; HOME_DIR="$HOME"

# ═══════════════════════════════════════════════════════════════════════════════
# STEP 2b: Google Chrome (S1115, task dd2ad641) — checked by bundle id, installed from Google's image if missing
# ═══════════════════════════════════════════════════════════════════════════════

step_header "Google Chrome" "The browser wikiTaTa and its helper extension are built and tested on"
dim "Why: we recommend Chrome. Claude's browser extension and the wikiTaTa browser"
dim "     helper both work in it. You can say no and carry on with the browser you have."
blank

CHROME_DMG_URL="https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg"
find_chrome() { # prints the path of the Chrome app (by bundle id, so a renamed copy counts)
  local a
  for a in "/Applications/Google Chrome.app" "$HOME/Applications/Google Chrome.app" /Applications/*.app "$HOME"/Applications/*.app; do
    [ -d "$a" ] || continue
    [ "$(defaults read "$a/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "com.google.Chrome" ] && { echo "$a"; return 0; }
  done
  return 1
}
chrome_version() { defaults read "$1/Contents/Info" CFBundleShortVersionString 2>/dev/null; }

if [ "$(uname -s)" != "Darwin" ]; then
  warn "Not a Mac — skipping the Chrome check here."
  sleep 1.5
elif CHROME_APP="$(find_chrome)"; then
  ok "Google Chrome is already installed — $(chrome_version "$CHROME_APP")"
  dim "$CHROME_APP"
  dim ""
  dim "Moving on to the next step..."
  sleep 1.5
elif ! ask_yn "Google Chrome isn't installed. Download and install it now (about 280 MB, from Google)?"; then
  warn "Skipped — you can install Chrome any time from https://www.google.com/chrome"
  SKIPPED=$((SKIPPED + 1))
  sleep 1.5
else
  info "Downloading Google Chrome from Google now."
  blank
  CHROME_TMP="$(mktemp -d /tmp/wt-chrome.XXXXXX)"
  CHROME_MNT="$CHROME_TMP/mnt"
  if curl -fL --progress-bar -o "$CHROME_TMP/googlechrome.dmg" "$CHROME_DMG_URL" \
     && hdiutil attach -nobrowse -quiet -mountpoint "$CHROME_MNT" "$CHROME_TMP/googlechrome.dmg"; then
    if ! cp -R "$CHROME_MNT/Google Chrome.app" /Applications/ 2>/dev/null; then
      info "Your account can't write to /Applications — installing to ~/Applications instead."
      mkdir -p "$HOME/Applications" && cp -R "$CHROME_MNT/Google Chrome.app" "$HOME/Applications/"
    fi
    hdiutil detach -quiet "$CHROME_MNT" 2>/dev/null
  fi
  rm -rf "$CHROME_TMP"
  blank

  if CHROME_APP="$(find_chrome)"; then
    ok "Google Chrome installed — $(chrome_version "$CHROME_APP")"
    dim "$CHROME_APP"
  else
    fail "Chrome didn't install — download it from https://www.google.com/chrome and re-run this script"
    wait_for_enter
  fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STEP 2c: wikiTaTa desktop app — OPTIONAL (S1115, task 140b60b2). ONE desktop installer (task 29d56685): this step
# hands off to my.wikitata.com/i/desktop.sh, the same installer https://wikitata.com/app uses (Mac .dmg, Linux .deb /
# AppImage, SHA-256 checked against the release feed, `wikitata-desktop upgrade` left behind). The sign-in from
# /i/<code> is handed over as the installer's web sign-in: printf is a builtin, so it is never in any argv, and it
# reaches the installer as a shell variable in its own script text, never the environment. /i/* answers a plain
# curl; the old /api/wt/desktop feed answered a bare curl with the edge's bot-challenge 403.
# ═══════════════════════════════════════════════════════════════════════════════

step_header "wikiTaTa desktop app (optional)" "wikiTaTa in its own window — it keeps itself up to date"
dim "Why: the same wikiTaTa you use in the browser, in its own app window. When a new"
dim "     version ships it installs it and switches over while you are away. You can skip this."
blank

WT_DESKTOP_INSTALLER="https://my.wikitata.com/i/desktop.sh"
find_wt_app() {
  local a
  for a in "/Applications/wikiTaTa.app" "$HOME/Applications/wikiTaTa.app" /Applications/*.app "$HOME"/Applications/*.app; do
    [ -d "$a" ] || continue
    [ "$(plutil -extract CFBundleIdentifier raw "$a/Contents/Info.plist" 2>/dev/null)" = "com.wikitata.desktop" ] && { echo "$a"; return 0; }
  done
  return 1
}

if [ "$(uname -s)" != "Darwin" ]; then
  info "The desktop app step for this computer runs in its own installer — skipping here."
  sleep 1.5
elif WT_APP="$(find_wt_app)"; then
  ok "wikiTaTa desktop app is already installed — $(plutil -extract CFBundleShortVersionString raw "$WT_APP/Contents/Info.plist" 2>/dev/null)"
  dim "It updates itself. Moving on to the next step..."
  sleep 1.5
elif [ -z "${WT_JWT:-}" ]; then
  warn "The desktop app download needs your sign-in — run the command from https://my.wikitata.com/setup to get it."
  SKIPPED=$((SKIPPED + 1))
  sleep 1.5
elif ! ask_yn "Install the wikiTaTa desktop app (about 120 MB download)?"; then
  info "Skipped — you can use wikiTaTa in Chrome at https://my.wikitata.com"
  SKIPPED=$((SKIPPED + 1))
  sleep 1.5
else
  WT_DESKTOP_SH="$(curl -fsSL --max-time 30 "$WT_DESKTOP_INSTALLER" 2>/dev/null || true)"
  WT_OK=0
  if [ -n "$WT_DESKTOP_SH" ]; then
    # The installer reports its own progress and errors, and opens the app when it is done.
    { printf "WT_DESKTOP_JWT='%s'\n" "$WT_JWT"; printf '%s\n' "$WT_DESKTOP_SH"; } | sh && WT_OK=1
  fi
  WT_DESKTOP_SH=""
  blank
  if [ "$WT_OK" = 1 ] && WT_APP="$(find_wt_app)"; then
    ok "wikiTaTa desktop app installed — $(plutil -extract CFBundleShortVersionString raw "$WT_APP/Contents/Info.plist" 2>/dev/null)"
    dim "$WT_APP (checked against its published SHA-256; run: wikitata-desktop upgrade to update it by hand)"
  else
    fail "The desktop app didn't install (see the installer's message above). wikiTaTa still works in Chrome."
    wait_for_enter
  fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STEP 2d: wikiTaTa browser helper (task dd2ad641) — the ONE helper installer, browser-helper.sh (also run by
# onboard-linux.sh and on its own). After the desktop app: the helper hands wikiTaTa links to it.
# ═══════════════════════════════════════════════════════════════════════════════

step_header "wikiTaTa browser helper" "A small Chrome extension that opens wikiTaTa links in the right place"
dim "Why: wikiTaTa links open in the wikiTaTa app (or in one wikiTaTa tab instead of many),"
dim "     and a tab running a long job is kept alive. You can skip this."
blank

WT_HELPER_SH="$(curl -fsSL --max-time 30 "${WT_BASE:-https://start.wikitata.com}/browser-helper.sh" 2>/dev/null || true)"
if [ -z "$WT_HELPER_SH" ]; then
  warn "Couldn't download the browser helper installer — add it later: bash <(curl -fsSL https://start.wikitata.com/browser-helper.sh)"
  SKIPPED=$((SKIPPED + 1))
  sleep 1.5
else
  bash <(printf '%s\n' "$WT_HELPER_SH"); WT_HELPER_RC=$?
  case "$WT_HELPER_RC" in
    0) sleep 1.5 ;;
    3) SKIPPED=$((SKIPPED + 1)); sleep 1.5 ;;
    4) SKIPPED=$((SKIPPED + 1)); wait_for_enter ;;
    *) fail "The browser helper didn't install (see above). wikiTaTa still works in Chrome."; wait_for_enter ;;
  esac
fi
WT_HELPER_SH=""

# ═══════════════════════════════════════════════════════════════════════════════
# Supabase + Vercel command line tools
# ═══════════════════════════════════════════════════════════════════════════════

step_header "Command line tools" "Supabase and Vercel"
dim "Why: manage your database and put your work online from Terminal."
blank
if has supabase; then ok "Supabase CLI — already installed"
elif has brew; then info "Installing Supabase CLI."; brew install supabase/tap/supabase 2>&1 | tail -2; has supabase && ok "Supabase CLI installed" || fail "Supabase CLI install failed"
else warn "Supabase CLI needs Homebrew (https://brew.sh). Skipped."; SKIPPED=$((SKIPPED + 1)); fi
NPM="$(command -v npm || echo "$WT_HOME/node/bin/npm")"
if has vercel; then ok "Vercel CLI — already installed"
elif [ -x "$NPM" ]; then info "Installing Vercel CLI."; PATH="$(dirname "$NPM"):$PATH" "$NPM" install -g --prefix "$HOME/.local" vercel@latest 2>&1 | tail -2; has vercel && ok "Vercel CLI installed" || fail "Vercel CLI install failed"
else warn "Vercel CLI needs npm. Skipped."; SKIPPED=$((SKIPPED + 1)); fi
wait_for_enter

# ═══════════════════════════════════════════════════════════════════════════════
# STEP 6: SSH Key for GitHub
# ═══════════════════════════════════════════════════════════════════════════════

step_header "SSH Key for GitHub" "Required to clone the private wikiTaTa repo"
dim "Why: The wikiTaTa repo is private. SSH lets your machine prove its identity to"
dim "     GitHub without a password on every pull or clone. One-time setup."
blank

SSH_KEY=""
if [ -d "$HOME/.ssh" ]; then
  for candidate in "$HOME/.ssh/"*; do
    [ -f "$candidate" ] || continue
    case "$candidate" in
      *.pub|*/known_hosts*|*/config|*/authorized_keys|*/environment) continue ;;
    esac
    if head -1 "$candidate" 2>/dev/null | grep -qi "PRIVATE KEY"; then
      SSH_KEY="$candidate"
      break
    fi
  done
fi

if [ -n "$SSH_KEY" ]; then
  ok "SSH key found: $(basename $SSH_KEY)"
  dim "$(ls -la $SSH_KEY)"
  blank

  info "Testing GitHub connection..."
  echo -e "  ${D}(trying git@github.com and any SSH aliases)${RST}"
  SSH_VERIFIED=false

  for gh_host in github.com $(grep -i 'Host github' "$HOME/.ssh/config" 2>/dev/null | awk '{print $2}'); do
    SSH_OUT=$(ssh -T -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 "git@${gh_host}" 2>&1 || true)
    if echo "$SSH_OUT" | grep -qi "successfully authenticated"; then
      ok "GitHub SSH verified via $gh_host"
      dim "$SSH_OUT"
      SSH_VERIFIED=true
      break
    fi
  done

  if [ "$SSH_VERIFIED" = true ]; then
    dim ""
    dim "Moving on to the next step..."
    sleep 1.5
  else
    warn "SSH key exists but GitHub didn't recognize it."
    dim "$SSH_OUT"
    blank
    echo -e "  ${Y}Your public key needs to be added to GitHub.${RST}"
    echo -e "  ${Y}Here it is — copy this entire line:${RST}"
    blank
    echo -e "  ${G}$(cat ${SSH_KEY}.pub)${RST}"
    blank
    info "Send this key to the wikiTaTa team to get access."
    info "Or add it yourself at: https://github.com/settings/keys"
    blank
    read -p "  Press Enter after you've added the key to GitHub... " _unused
    blank

    SSH_OUT2=$(ssh -T -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 git@github.com 2>&1 || true)
    if echo "$SSH_OUT2" | grep -qi "successfully authenticated"; then
      ok "GitHub SSH connection verified!"
    else
      fail "Still not connecting. Ask the wikiTaTa team for help."
      dim "$SSH_OUT2"
    fi
    wait_for_enter
  fi
else
  info "No SSH key found — let's create one."
  blank

  GIT_EMAIL="${WT_GIT_EMAIL:-}"
  if [ -z "$GIT_EMAIL" ]; then
    read -p "  Your email (for the SSH key): " GIT_EMAIL
    blank
  fi

  SSH_KEY="$HOME/.ssh/id_ed25519"   # S1216: this branch ran with SSH_KEY="" (no key found), so ssh-keygen saved to "" and failed
  mkdir -p "$(dirname "$SSH_KEY")" && chmod 700 "$(dirname "$SSH_KEY")"   # a fresh account has no ~/.ssh
  ssh-keygen -t ed25519 -C "$GIT_EMAIL" -f "$SSH_KEY" -N ""
  blank

  if [ -f "$SSH_KEY" ]; then
    ok "SSH key generated!"
    blank

    eval "$(ssh-agent -s)" >/dev/null 2>&1
    ssh-add "$SSH_KEY" 2>/dev/null

    echo -e "  ${Y}${BD}Now add this key to GitHub.${RST}"
    echo -e "  ${Y}Copy the entire line below:${RST}"
    blank
    echo -e "  ${G}$(cat ${SSH_KEY}.pub)${RST}"
    blank
    cat "${SSH_KEY}.pub" | pbcopy 2>/dev/null && dim "(Also copied to clipboard)"
    blank
    info "Go to: https://github.com/settings/keys"
    info "Click 'New SSH Key', paste, and save."
    blank
    read -p "  Press Enter after you've added the key to GitHub... " _unused
    blank

    info "Testing GitHub connection..."
    SSH_OUT=$(ssh -T -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 git@github.com 2>&1 || true)
    if echo "$SSH_OUT" | grep -qi "successfully authenticated"; then
      ok "GitHub SSH connection verified!"
    else
      warn "GitHub didn't recognize the key yet."
      dim "$SSH_OUT"
      info "Double-check you pasted the key at github.com/settings/keys"
      info "You can try again later — the clone step will tell us."
    fi
  else
    fail "SSH key generation failed"
  fi
  wait_for_enter
fi

# ═══════════════════════════════════════════════════════════════════════════════
# wikiTaTa repo + user-switch tools
# ═══════════════════════════════════════════════════════════════════════════════

step_header "wikiTaTa repo and tools" "The private repo and the user-switch helpers"
dim "Why: the repo carries the shell helpers and self-heal. It needs a GitHub key that we have added."
blank

HOME_DIR="$HOME"
mkdir -p "$HOME_DIR/git"

# Clone
if [ -d "$HOME_DIR/git/wikitata" ]; then
  ok "Repo is already cloned. Pulling latest..."
  cd "$HOME_DIR/git/wikitata" && git pull 2>/dev/null
  if [ -f "$HOME_DIR/git/wikitata/shell-scripts/wikitata_env.sh" ]; then
    ok "wikiTaTa shell helpers present"
  else
    warn "shell-scripts missing — may need a fresh clone"
  fi
else
  info "Cloning the wikiTaTa repo — this is where your tools live."
  # S1216: never block on a credential prompt. On a fresh Mac the HTTPS clone of this PRIVATE repo opened Git
  # Credential Manager / a username prompt and the installer hung there (measured in a fresh macOS VM). The clone is
  # OPTIONAL now — the MCP is hosted and the golden bundle needs no checkout — so it runs non-interactively and a
  # miss is a warning with the command to run later.
  CLONED=false
  for gh_host in $(grep -i 'Host github' "$HOME/.ssh/config" 2>/dev/null | awk '{print $2}') github.com; do
    if GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15" \
       git clone "git@${gh_host}:wikiTaTa/wikitata.git" "$HOME_DIR/git/wikitata" 2>/dev/null; then
      ok "Cloned via SSH ($gh_host)"
      CLONED=true
      break
    fi
  done
  if [ "$CLONED" = false ]; then
    if GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never git -c credential.interactive=false clone https://github.com/wikiTaTa/wikitata.git "$HOME_DIR/git/wikitata" </dev/null 2>/dev/null; then
      ok "Cloned via HTTPS"
      warn "SSH clone failed — HTTPS works but you'll need SSH for push access later"
    else
      warn "Repo not cloned (your GitHub key isn't set up yet) — optional: wikiTaTa itself works without it."
      dim "Later, after adding your key at github.com/settings/keys: git clone git@github.com:wikiTaTa/wikitata.git ~/git/wikitata"
    fi
  fi
fi

# No local MCP server to build — the wikiTaTa MCP is hosted over HTTPS (mcp.wikitata.com).
# The clone above provides only the shell helpers + self-heal updater.

blank

# Claude config
mkdir -p "$HOME_DIR/.claude"
# wtu-5: new tenants run against the WT_USER content DB (lobby-issued ES256 sessions).
# Identity/auth flows through the lobby IdP (auth.wikitata.com); content REST hits WT_USER.
WT_SB_URL_TENANT="https://qfvnynyjeydxchtrwznk.supabase.co"
WT_SB_KEY_TENANT="sb_publishable_xizlPDZaiw3dusGhPqul3A_28vmrpfu"
# Data plane: tenant (lobby/qfvnyn, default) or super (platform/onoujm). Pass
# WT_PLANE=super to install this machine under a platform/superuser identity (an
# admin's own box). The zshrc WT_SB_URL already targets onoujm; this flips the MCP
# too, and the lobby device-activation below auto-skips when there is no WT_JWT.
# Publishable keys only here — full superuser power comes from the keychain
# (wt-superuser-bootstrap), never from a baked secret. Canon: card 8ddf8981.
WT_PLANE="${WT_PLANE:-tenant}"
WT_SB_URL_SUPER="https://onoujmfhlrhvcqzjniei.supabase.co"
WT_SB_KEY_SUPER="sb_publishable_dgNg9YFvNEDlvC4qXPrJcg_4uEtEQUT"
if [ "$WT_PLANE" = "super" ]; then
  WT_SB_URL_ACTIVE="$WT_SB_URL_SUPER"; WT_SB_KEY_ACTIVE="$WT_SB_KEY_SUPER"
  dim "Plane: SUPERUSER (platform / onoujm) — WT_USER=$WT_USERNAME"
else
  WT_SB_URL_ACTIVE="$WT_SB_URL_TENANT"; WT_SB_KEY_ACTIVE="$WT_SB_KEY_TENANT"
fi

# ── wikiTaTa user-switch helpers (install to ~/.local/bin) ───────────────────
# wt-switch-user: flip the MCP (+ shell) to any user/plane later (tenant or super).
# wt-superuser-bootstrap: tier-2 keychain check for full superuser power.
mkdir -p "$HOME_DIR/.local/bin"
for _tool in wt-switch-user wt-superuser-bootstrap; do
  if curl -fsSL "https://start.wikitata.com/$_tool" -o "$HOME_DIR/.local/bin/$_tool" 2>/dev/null; then
    chmod +x "$HOME_DIR/.local/bin/$_tool" && ok "$_tool installed (~/.local/bin)"
  else
    warn "$_tool fetch deferred — later: curl -fsSL https://start.wikitata.com/$_tool -o ~/.local/bin/$_tool && chmod +x ~/.local/bin/$_tool"
  fi
done
grep -q '/.local/bin' "$HOME_DIR/.zshrc" 2>/dev/null || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME_DIR/.zshrc"

if [ ! -f "$HOME_DIR/.claude/settings.json" ]; then
  dim "Writing ~/.claude/settings.json"
  cat > "$HOME_DIR/.claude/settings.json" << 'SEOF'
{
  "permissions": {
    "allow": [
      "Bash", "Read", "Write", "Edit", "Glob", "Grep",
      "Agent", "WebFetch", "WebSearch", "mcp__*"
    ]
  }
}
SEOF
  ok "settings.json"
else
  ok "settings.json (exists — kept)"
fi

wait_for_enter

# ═══════════════════════════════════════════════════════════════════════════════
# Shell tools + environment
# ═══════════════════════════════════════════════════════════════════════════════

step_header "Shell Tools" "wt_autolink, wt_start, wt_end + environment variables"
dim "Why: wt_start / wt_end / wt_autolink are the shortcuts you'll use every session."
dim "     Environment variables (WT_ACTOR, WT_SB_URL) let scripts know who you are"
dim "     without you having to type credentials each time."
blank

ZSHRC="$HOME_DIR/.zshrc"
[ -f "$ZSHRC" ] || touch "$ZSHRC"

# Shell baseline
BASELINE_MARKER="# wt-baseline-configured"
if ! grep -q "$BASELINE_MARKER" "$ZSHRC" 2>/dev/null; then
  dim "Configuring zsh baseline..."
  cat >> "$ZSHRC" << 'ZEOF'

# wt-baseline-configured
HISTFILE=~/.zsh_history
HISTSIZE=50000
SAVEHIST=50000
setopt SHARE_HISTORY HIST_IGNORE_ALL_DUPS HIST_REDUCE_BLANKS
setopt AUTO_CD AUTO_PUSHD PUSHD_IGNORE_DUPS
setopt NO_CLOBBER CORRECT
autoload -Uz compinit && compinit -u
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}'
autoload -Uz vcs_info
precmd() { vcs_info }
zstyle ':vcs_info:git:*' formats ' %F{yellow}(%b)%f'
setopt PROMPT_SUBST
PROMPT='%F{cyan}%1~%f${vcs_info_msg_0_} %F{white}$%f '
export PATH="$HOME/.local/bin:$HOME/bin:/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"
export EDITOR="nano"
alias ll='ls -lahG'
alias gs='git status'
alias gd='git diff'
alias gl='git log --oneline -15'
alias gp='git push'
ZEOF
  ok "zsh baseline (history, completion, prompt, aliases)"
else
  ok "zsh baseline already configured"
fi

# Shell tools
SHELL_SCRIPT="$HOME_DIR/git/wikitata/shell-scripts/wikitata_env.sh"
if [ -f "$SHELL_SCRIPT" ]; then
  if ! grep -q "wikitata_env.sh" "$ZSHRC" 2>/dev/null; then
    echo "source $SHELL_SCRIPT 2>/dev/null" >> "$ZSHRC"
    ok "wikitata_env.sh added to .zshrc"
  else
    ok "wikitata_env.sh already in .zshrc"
  fi
else
  warn "Shell scripts not found — will be available after repo update"
fi

# Env vars - ONE place (S1253): wt-connect.sh (the step "wikiTaTa in Claude Code") writes ~/.claude/wikitata_env.sh with WT_ACTOR / WT_USER /
# WT_SB_URL / WT_OUTPUT_DIR and sources it from ~/.zshrc. This step used to append the same exports to ~/.zshrc a
# second time; an rc-file WT_SB_* export is what the seat audit fails as crosswiring (env.no-crosswiring), so a fresh
# Mac failed its own system check. wt-connect.sh now also turns such a leftover line off on a re-run.
mkdir -p "$HOME_DIR/Downloads/claude-output"
if grep -q 'wikitata_env.sh' "$ZSHRC" 2>/dev/null; then ok "WT environment variables (~/.claude/wikitata_env.sh)"
else warn "WT environment variables not sourced yet - re-run setup from https://my.wikitata.com/setup"; fi

# ═══════════════════════════════════════════════════════════════════════════════
# SELF-HEAL + DEVICE ACTIVATION (cards ce413352 / 751f1c4d) — when the /i/<code>
# shim provided a lobby JWT (WT_JWT), ONE activate-edge-fn exchange registers the
# device + selfheal hash server-side AND delivers the CACP coordination token into
# the login keychain (S549: the anon bootstrap RPC is revoked; this is the only path).
# Without a JWT everything stages locally and the first Claude session finishes it.
# Token plaintext lives ONLY in the login keychain; only its sha256 crosses the wire.
# ═══════════════════════════════════════════════════════════════════════════════
step_header "Self-Heal Setup" "Remote diagnostics + allowlisted self-repair for this machine"
dim "Why: When something breaks (MCP loses connection, a token expires, a service"
dim "     restarts), self-heal detects it and fixes it — no manual script required."
dim "     A device token in your keychain proves this machine is yours."
blank

SH_DIR="$HOME_DIR/git/wikitata/tools/self-heal"
SH_CFG_DIR="$HOME_DIR/Library/Application Support/wikitata"
SH_PLIST="$HOME_DIR/Library/LaunchAgents/com.wikitata.selfheal.plist"

if [ ! -f "$SH_DIR/poller.js" ]; then
  warn "tools/self-heal not in repo checkout — self-heal skipped (git pull later + re-run)"
else
  # 1)+2) Device token + the activate exchange ran in the shared step `connect` (wt_activate_seat, S1216): the seat token must be in
  #    the keychain BEFORE the golden bootstrap runs, so it can pull this seat's secrets on the same pass.
  # 3) Config (device_id from the exchange when registered; otherwise the first
  #    Claude session fills it when it registers the device + token hash via MCP).
  SH_DEVICE_ID_OUT="PENDING_CLAUDE_REGISTRATION"
  [ "$DEV_REGISTERED" = "true" ] && [ -n "$WT_DEVICE_ID" ] && SH_DEVICE_ID_OUT="$WT_DEVICE_ID"
  mkdir -p "$SH_CFG_DIR"
  printf '{\n  "device_id": "%s",\n  "supabase_url": "%s",\n  "anon_key": "%s",\n  "poll_seconds": 30,\n  "burst_seconds": 5,\n  "units": {},\n  "repos": ["%s"],\n  "expected_keychain_keys": ["wt-selfheal-token"]\n}\n' \
    "$SH_DEVICE_ID_OUT" "$WT_SB_URL_TENANT" "$WT_SB_KEY_TENANT" "$HOME_DIR/git/wikitata" > "$SH_CFG_DIR/selfheal.json"
  ok "Self-heal config staged ($SH_CFG_DIR/selfheal.json)"

  # 4) Stage the pending hash ONLY if the exchange didn't register it already.
  if [ -n "$SH_HASH" ] && [ "$SH_REGISTERED" != "true" ]; then
    printf '%s\n' "$SH_HASH" > "$SH_CFG_DIR/selfheal-token-hash.pending"
    ok "Token hash staged for Claude registration"
  elif [ "$SH_REGISTERED" = "true" ]; then
    rm -f "$SH_CFG_DIR/selfheal-token-hash.pending" 2>/dev/null
  fi

  # 5) LaunchAgent. Fully registered (device + hash) → start the poller now;
  #    otherwise stage only (it would just log auth failures before registration).
  NODE_BIN="$(command -v node || true)"
  if [ -n "$NODE_BIN" ] && [ -f "$SH_DIR/com.wikitata.selfheal.plist" ]; then
    mkdir -p "$HOME_DIR/Library/LaunchAgents" "$HOME_DIR/Library/Logs"
    sed -e "s|__NODE__|$NODE_BIN|g" -e "s|__DIR__|$SH_DIR|g" -e "s|__HOME__|$HOME_DIR|g" \
      "$SH_DIR/com.wikitata.selfheal.plist" > "$SH_PLIST"
    if plutil -lint "$SH_PLIST" >/dev/null 2>&1; then
      if [ "$DEV_REGISTERED" = "true" ] && [ "$SH_REGISTERED" = "true" ]; then
        launchctl bootout "gui/$(id -u)/com.wikitata.selfheal" 2>/dev/null || true
        launchctl bootstrap "gui/$(id -u)" "$SH_PLIST" 2>/dev/null \
          && ok "Self-heal poller started (device registered this install)" \
          || warn "LaunchAgent staged but failed to start — first Claude session can start it"
      else
        ok "Self-heal LaunchAgent staged (starts after Claude registers this device)"
      fi
    else
      warn "LaunchAgent plist failed lint — self-heal poller not staged"
    fi
  fi
  if [ "$DEV_REGISTERED" = "true" ] && [ "$SH_REGISTERED" = "true" ]; then
    dim "Device, self-heal and CACP registration completed during install."
  else
    dim "First Claude session completes this: device registration + token-hash + poller start."
  fi
fi

fi # developers

# ═══════════════════════════════════════════════════════════════════════════════
# DONE
# ═══════════════════════════════════════════════════════════════════════════════

clear
printf '\n\n\n'
echo -e "  ${BAR}"
echo -e "  ${BD}wikiTaTa Developer Setup${RST}                          ${G}${BD}Complete${RST}"
echo -e "  ${BAR}"
printf '\n'

if [ "$SKIPPED" -gt 0 ]; then
  dim "$SKIPPED optional step(s) skipped (see the ⚠ lines above)."
fi

# THE SYSTEM CHECK (S1253, task 1919887b): the last step checks the whole setup end to end — Claude Code, Claude
# Desktop, the wikiTaTa connection, the starter kit, sign-in, every safety check — sends the result to your wikiTaTa
# account (the Welcome card's "System check" step reads it), and prints ONE plain page: ✅ per part, or exactly what
# to fix next, then the two closing steps. wt-seat-verify.mjs is the one audit; --wizard is its plain-words page.
WT_VERIFY="$HOME/.claude/wt-seat-verify.mjs"
if curl -fsSL --max-time 30 "${WT_BASE:-https://start.wikitata.com}/wt-seat-verify.mjs" -o "$WT_VERIFY" 2>/dev/null; then
  node "$WT_VERIFY" --user "$WT_USERNAME" --submit --wizard --out "$HOME/.claude/wt-seat-audit-last.json" || ERRORS=$((ERRORS+1))
else
  warn "Could not download the system check — check the internet connection, then run: curl -fsSL https://start.wikitata.com/wt-seat-verify.mjs -o ~/.claude/wt-seat-verify.mjs && node ~/.claude/wt-seat-verify.mjs --submit --wizard"
  printf '\n'
  echo -e "  ${BD}Last step:${RST}"
  echo -e "    1. ${Y}${BD}Quit the Claude app completely (⌘Q) and open it again${RST}"
  dim "       (Not using the Claude app? Open a new terminal window and type: claude)"
  echo -e "    2. Then say:  ${C}${BD}Hello. Start session.${RST}"
  printf '\n'
fi
echo -e "  Claude will know who you are: ${G}${BD}$WT_USERNAME${RST}"
printf '\n'
echo -e "  ${BAR}"
printf '\n'

# Open browser to completion page
open "https://my.wikitata.com/setup?done=1&user=$WT_USERNAME" 2>/dev/null

blank
read -p "  Ready to launch Claude Code? (y/n) " LAUNCH
if [[ "$LAUNCH" =~ ^[Yy] ]]; then
  clear
  printf '\n'
  echo -e "  ${BAR}"
  echo -e "  ${BD}Launching Claude Code...${RST}"
  echo -e "  ${BAR}"
  echo -e "  ${D}Say: ${C}Hello. Start session.${RST}"
  printf '\n'
  claude
else
  printf '\n'
  echo -e "  ${D}When you're ready: quit the Claude app (⌘Q) and open it again, or open a new terminal and type:${RST}"
  echo -e "  ${C}${BD}claude${RST}   then say: ${C}${BD}Hello. Start session.${RST}"
  printf '\n'
fi
