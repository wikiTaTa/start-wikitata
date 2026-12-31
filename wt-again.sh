# wt-again.sh: what the Terminal installers do when a step did not work (tasks 6ba010b2, c036f3be). Sourced by setup.sh (Mac) and
# onboard-linux.sh, one copy for both. A setup code works once, so "run the command again" is no way out: the SAME run says what was
# not done and why, and goes on from that step. The reason words are those of the app's step help.
WT_TTY="${WT_HELP_TTY:-/dev/tty}"; WT_TICKET=""
wt_ask() { local a; printf '%b' "$1" >&2; IFS= read -r a <"$WT_TTY" || a="$2"; printf '%s' "$a"; }
wt_why() { # code: why it did not work, and what helps
  case "$1" in
    cancelled)  echo "It was cancelled." ;;
    offline)    echo "The internet could not be reached. Check the connection." ;;
    server)     echo "The server did not answer as it should. Wait a minute." ;;
    changed)    echo "The download did not arrive complete, so it was not used." ;;
    refused)    echo "The download did not pass the safety checks, so it was not used." ;;
    space)      echo "There is not enough free space on this computer. Free some space first." ;;
    permission) echo "This computer did not let the installer make the change." ;;
    password)   echo "The password was not accepted, or the question was cancelled. It is the one you use to sign in to this computer." ;;
    *)          echo "The reason is not known yet." ;;
  esac
}
wt_plain() { printf '%s' "$1" | tr '\n\t' '  ' | tr -d '"\\' | tr -d '\000-\037' | cut -c1-"$2"; }
wt_support() { # step code detail tries outcome: shows everything that is sent, and sends it only with a mail address typed by the person
  local sys mail got num dev="$HOME/.config/wikitata"
  if [ "$(uname -s)" = Darwin ]; then sys="macOS $(sw_vers -productVersion) $(uname -m)"; else sys="$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-Linux}") $(uname -m)"; fi
  printf '\n  This is all that is sent. No password or key is in it.\n    Step: %s\n    Reason: %s\n    Error: %s\n    Tries: %s\n    System: %s\n' "$1" "$(wt_why "$2")" "$3" "$4" "$sys" >&2
  mail="$(wt_ask '  Your mail address for the answer (leave empty to send nothing): ' '' | tr -cd 'A-Za-z0-9._%+@-')"
  [ -n "$mail" ] || { echo '  Nothing was sent.' >&2; return 0; }
  mkdir -p "$dev" && chmod 700 "$dev"; [ -s "$dev/help-device" ] || od -An -N16 -tx1 /dev/urandom | tr -d ' \n' >"$dev/help-device"
  got="$(printf '{"flow":"add-computer","step":"%s","outcome":"%s","code":"%s","detail":"%s","tries":%s,"system":"%s","email":"%s","device":"%s"}' \
    "$(wt_plain "$1" 60)" "$5" "$2" "$(wt_plain "$3" 300)" "$4" "$(wt_plain "$sys" 120)" "$mail" "$(cat "$dev/help-device")" \
    | curl -sS -m 20 -X POST -H 'Content-Type: application/json' --data-binary @- "${WT_ORIGIN:-https://my.wikitata.com}/i/help" 2>/dev/null)"
  num="$(printf '%s' "$got" | sed -n 's/.*"ticket":\([0-9][0-9]*\).*/\1/p')"
  if [ -n "$num" ]; then WT_TICKET="$num"; printf '  Support has it. Your ticket number is %s. The answer comes by mail to %s.\n' "$num" "$mail" >&2
  else echo '  It could not be sent. Please write to support@wikitata.com.' >&2; fi
}
wt_again() { # step code detail tries outcome: 0 = the person wants another try, 1 = stop here
  { : <"$WT_TTY"; } 2>/dev/null || { echo '  Help: support@wikitata.com' >&2; return 1; }   # nobody there to answer
  while :; do
    [ "$4" -ge 3 ] && [ -z "$WT_TICKET" ] && printf '\n  Contact wikiTaTa support?\n' >&2
    case "$(wt_ask '\n  Press Enter to try again, s to contact support, q to stop: ' q)" in
      s|S) wt_support "$@" ;;
      q|Q) return 1 ;;
      *) return 0 ;;
    esac
  done
}
