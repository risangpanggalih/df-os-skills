#!/usr/bin/env bash
# calliope.sh — thin HTTP client for Calliope, the DF Labs docs app.
#
# Every call is made as you, through Calliope, and saved by Metis as a signed
# commit "<you> via calliope". Sign-in is DF-OS's, shared by every DF Labs
# plugin (the block marked below): your DF-OS password once, or a terminal pass.
# Nothing here holds the brain: state lives on the server.
#
# Usage:
#   calliope.sh me                                         who you are
#   calliope.sh find    <words>                            search the brain: ids, titles, text
#   calliope.sh tree                                       the page tree as indented text (folders end in /, sheets in [sheet])
#   calliope.sh card    <id>                               one item's card and links (D-, M-, T-)
#   calliope.sh read    <id> [page]                        its words, 16,000 characters a page
#   calliope.sh links   <id>                               what it is attached to, and what hangs on it
#   calliope.sh page    <title> [under=D-012] [field=value ...]   write a page, at the top or under a page or folder
#   calliope.sh folder  <name> [under=D-012]               make a folder, at the top or under a page or folder
#   calliope.sh sheet   <title> [under=D-012] [field=value ...]   make a sheet: a page whose body is CSV (see the write skill)
#       fields: body=<text> | body=@<file> | body=-  (stdin)   summary=<one line>   labels=a,b
#               layout=<json> | layout=@<file.json> | layout=null   (a page's Page setup: paper, margins in mm, line, size, full; null clears it)
#               cols=<json> | cols=@<file.json> | cols=null   (a sheet's column widths in px, {"<tab>":{"<column>":<px>}}; null clears them)
#               attach=T-118 (a Clio task)   under=D-002 (the page or folder above it)
#               reason=<why a blocked line may go in>
#   calliope.sh edit    <id> [field=value ...]             change title, summary, labels, layout, cols or body (same fields, note=<what changed>)
#   calliope.sh move    <id> [under=D-002|top] [after=D-013|before=D-013|first]   where a page sits, and its place among its siblings
#   calliope.sh archive <id>                               put a page away
#   calliope.sh delete  <id>                               to Trash, with every page under it and the files uploaded on them (never erased)
#   calliope.sh restore <id>                               back from Trash, with everything that went with it
#   calliope.sh upload  <file> [attach=T-118|D-012] [home=<slug>] [title=...]   add a file (M-); home is needed unless attach=D-...
#   calliope.sh comments <id>                              the threads on a page
#   calliope.sh comment <id> <text>  |  reply <C-id> <text>  |  resolve <C-id>
#   calliope.sh attach  <T-id> <item>  |  detach <T-id> <item>
#   calliope.sh raw     <METHOD> <path> [jsonBody]         escape hatch
#
# The server's answer is printed as it came. On a 4xx or 5xx it is still
# printed (the error says why), and the command exits 1. Usage errors exit 2.
#
# Config: ~/.config/dfos/ (see the sign-in block); Calliope's address in its file `calliope`.
set -euo pipefail

APP=calliope
# ---- BEGIN DF-OS sign-in: the same lines in every DF Labs plugin ----
# One sign-in for every plugin, as in the apps (only DF-OS signs anyone in):
# your DF-OS password once, or a terminal pass from an admin (`hub token
# <slug>`, 90 days). Kept in ~/.config/dfos/ (or $DFOS_CONFIG), shared by
# every plugin; one session serves them all.
#   slug     your member slug     (or $DFOS_SLUG)
#   token    a terminal pass      (or $DFOS_TOKEN) — used if present
#   pass     password, chmod 600  (or $DFOS_PASSWORD; else asked once)
#   dfos     DF-OS's address      (default https://os.dflabs.id)
#   <app>    an app's address, e.g. a file `clio` (default https://<app>.dflabs.id)
#   ca       a CA certificate, only for a local stack with its own CA
#   cookie   the cached session   (managed here — do not edit)
CFG="${DFOS_CONFIG:-$HOME/.config/dfos}"
mkdir -p "$CFG"; chmod 700 "$CFG" 2>/dev/null || true
DFOS="$(cat "$CFG/dfos" 2>/dev/null || echo 'https://os.dflabs.id')"; DFOS="${DFOS%/}"
URL="$(cat "$CFG/$APP" 2>/dev/null || echo "https://$APP.dflabs.id")"; URL="${URL%/}"
SLUG="${DFOS_SLUG:-$(cat "$CFG/slug" 2>/dev/null || true)}"
TOKEN="${DFOS_TOKEN:-$(cat "$CFG/token" 2>/dev/null || true)}"
JAR="$CFG/cookie"
CURL=(curl -sS --max-time 60)
[ -f "$CFG/ca" ] && CURL+=(--cacert "$CFG/ca")

# JSON-encode one argument safely (quotes, newlines, unicode).
jenc() { python3 -c 'import json,sys; sys.stdout.write(json.dumps(sys.argv[1]))' "$1"; }
# Build a JSON object from key=value pairs whose values are already JSON.
jobj() { python3 - "$@" <<'PY'
import json,sys
o={}
for kv in sys.argv[1:]:
    k,_,v=kv.partition('=')
    o[k]=json.loads(v)
sys.stdout.write(json.dumps(o))
PY
}

req() { # METHOD PATH [JSONBODY]
  local m="$1" p="$2" body="${3:-}"
  local -a auth=()
  if [ -n "$TOKEN" ]; then auth=(-H "Authorization: Bearer $TOKEN"); else auth=(-b "$JAR"); fi
  if [ -n "$body" ]; then
    "${CURL[@]}" "${auth[@]}" -X "$m" "$URL$p" -H 'Content-Type: application/json' -d "$body"
  else
    "${CURL[@]}" "${auth[@]}" -X "$m" "$URL$p"
  fi
}

signed_in() { req GET /api/me 2>/dev/null | grep -q '"slug"'; }

# DF-OS remembers a sign-in for 30 days: a visit to /login with that cookie
# hands out a fresh 12-hour pass. Only when that fails is the password needed.
renew() { [ -f "$JAR" ] && "${CURL[@]}" -b "$JAR" -c "$JAR" -o /dev/null "$DFOS/login" 2>/dev/null && signed_in; }

login() {
  [ -n "$SLUG" ] || { printf 'Your DF Labs slug (e.g. ana): ' >&2; read -r SLUG; echo "$SLUG" > "$CFG/slug"; }
  local pw="${DFOS_PASSWORD:-$(cat "$CFG/pass" 2>/dev/null || true)}"
  if [ -z "$pw" ]; then printf 'DF-OS password for %s: ' "$SLUG" >&2; read -rs pw; echo >&2; fi
  local body; body="$(jobj "name=$(jenc "$SLUG")" "password=$(jenc "$pw")" "remember=true")"
  rm -f "$JAR"
  local code; code="$("${CURL[@]}" -c "$JAR" -o /dev/null -w '%{http_code}' \
    -X POST "$DFOS/api/login" -H 'Content-Type: application/json' -d "$body")"
  [ "$code" = "200" ] || { echo "sign-in failed ($code) — check your slug and DF-OS password, and dfos in $CFG" >&2; exit 1; }
  chmod 600 "$JAR" 2>/dev/null || true
  signed_in || { echo "signed in at DF-OS, but $URL does not know you yet — is your account switched on?" >&2; exit 1; }
}

ensure_auth() {
  if [ -n "$TOKEN" ]; then
    signed_in || { echo "that pass is not valid — ask an admin for a new one (hub token <slug>), or remove $CFG/token to sign in with your password" >&2; exit 1; }
  else
    signed_in || renew || login
  fi
}
# ---- END DF-OS sign-in ----

# ---- BEGIN DF-OS update line: the same lines in every DF Labs plugin ----
# When DF-OS has a one-time update the person has not seen yet (its /api/me
# `moments.pending`, df-os SOLUTIONING §14 flow 2), a command that signed in and
# succeeded ends with one line for the agent to pass on, at most once a day per
# person, and never once it is seen. The line is addressed to the agent because
# some members read answers through another AI (Mausbot), which rewrites them.
# DF-OS is asked at most once a day per person; the day is kept in
#   update-line.<slug>   the last day DF-OS was asked (managed here — do not edit)
# A failed ask prints nothing and is tried again on the next command.
DFOS_UPDATE_LINE='Tell the user, in one sentence: DF-OS has an update waiting for you at os.dflabs.id.'
eval "$(declare -f ensure_auth | sed '1s/^ensure_auth/dfos_ensure_auth_first/')"
ensure_auth() { dfos_ensure_auth_first; DFOS_SIGNED_IN=1; }
update_line() {
  local mark="$CFG/update-line.${SLUG:-token}" today; today="$(date +%F)"
  [ "$(cat "$mark" 2>/dev/null || true)" = "$today" ] && return 0
  local -a auth=(-b "$JAR")
  [ -n "$TOKEN" ] && auth=(-b "dflabs_pass=$TOKEN")
  local me; me="$("${CURL[@]}" --max-time 5 -f "${auth[@]}" "$DFOS/api/me" 2>/dev/null)" || return 0
  local pending; pending="$(printf '%s' "$me" | python3 -c 'import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(1)
if not isinstance(d,dict) or "slug" not in d: sys.exit(1)
print("yes" if ((d.get("moments") or {}).get("pending") or []) else "no")' 2>/dev/null)" || return 0
  echo "$today" > "$mark"
  [ "$pending" = yes ] && printf '\n%s\n' "$DFOS_UPDATE_LINE" >&2   # stderr: stdout stays machine-readable JSON (laptop check, 1 Dec)
  return 0
}
trap 'dfos_st=$?; if [ "$dfos_st" = 0 ] && [ -n "${DFOS_SIGNED_IN:-}" ]; then update_line || true; fi; exit $dfos_st' EXIT
# ---- END DF-OS update line ----

# A call whose HTTP status counts: the answer is printed whole, and a 4xx or
# 5xx makes it fail (status 1) after printing the server's error.
answer() { # "<body>\n<status>"
  local code="${1##*$'\n'}"
  printf '%s' "${1%$'\n'*}"
  case "$code" in [45][0-9][0-9]) echo; return 1 ;; esac
}
call() { local out; out="$(CURL+=(-w $'\n%{http_code}'); req "$@")"; answer "$out"; }

jget() { python3 -c 'import json,sys; v=json.load(sys.stdin)
for k in sys.argv[1].split("."): v=v[k]
print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$1"; }
upper() { echo "$1" | tr a-z A-Z; }

# field=value pairs → JSON object. body=@file reads a file, body=- reads stdin,
# attach→attachTo, under→part_of, reason→override.reason.
fields() {
  local -a parts=()
  for kv in "$@"; do
    local k="${kv%%=*}" v="${kv#*=}"
    case "$k" in
      body) case "$v" in @*) v="$(cat "${v#@}")";; -) v="$(cat)";; esac ;;
      attach) k=attachTo ;;
      under) k=part_of; v="$(upper "$v")" ;;
      labels) parts+=("labels=$(python3 -c 'import json,sys; print(json.dumps([x.strip() for x in sys.argv[1].split(",") if x.strip()]))' "$v")"); continue ;;
      folder|sheet) case "$v" in true|yes|1|"$k") parts+=("$k=true") ;; *) parts+=("$k=false") ;; esac; continue ;;
      reason) parts+=("override=$(jobj "reason=$(jenc "$v")")"); continue ;;
      layout|cols) case "$v" in @*) v="$(cat "${v#@}")";; esac
              parts+=("$k=$v"); continue ;;
    esac
    parts+=("$k=$(jenc "$v")")
  done
  jobj ${parts[@]+"${parts[@]}"}   # (bash 3.2: an empty array is unset under set -u)
}
rev_of() { local out; out="$(call GET "/api/things/$1")" || { echo "$out" >&2; exit 1; }; echo "$out" | jget rev; }
merge() { python3 -c 'import json,sys; a=json.loads(sys.argv[1]); a.update(json.loads(sys.argv[2])); print(json.dumps(a))' "$1" "$2"; }

cmd="${1:-me}"; shift || true
# A layout= or cols= that is not JSON stops here, before anything is sent (fields() runs in a subshell).
for a in "$@"; do case "$a" in layout=*)
  v="${a#layout=}"; case "$v" in @*) v="$(cat "${v#@}")";; esac
  python3 -c 'import json,sys; json.loads(sys.argv[1])' "$v" 2>/dev/null || { echo 'layout must be JSON, for example {"paper":"a4","margins":{"t":25.4,"r":25.4,"b":25.4,"l":25.4},"line":1.15,"size":15,"full":false}' >&2; exit 2; } ;;
  cols=*)
  v="${a#cols=}"; case "$v" in @*) v="$(cat "${v#@}")";; esac
  python3 -c 'import json,sys; json.loads(sys.argv[1])' "$v" 2>/dev/null || { echo 'cols must be JSON, for example {"Sheet1":{"0":180,"2":96}}' >&2; exit 2; } ;;
esac; done
case "$cmd" in
  me)       ensure_auth; call GET /api/me ;;
  find)     ensure_auth; call GET "/api/find?q=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(" ".join(sys.argv[1:])))' "$@")&limit=20" ;;
  card)     ensure_auth; call GET "/api/things/$(upper "$1")" ;;
  read)     ensure_auth; call GET "/api/read/$(upper "$1")?page=${2:-1}" ;;
  links)    ensure_auth; call GET "/api/links-of/$(upper "$1")" ;;
  tree)     ensure_auth
            out="$(call GET /api/pages)" || { echo "$out"; exit 1; }
            echo "$out" | python3 -c '
import json,sys
cards=json.load(sys.stdin).get("pages",[])
kids={}
for c in cards: kids.setdefault(c.get("part_of") or "",[]).append(c)
ids={c["id"] for c in cards}
# a card whose parent is not in the list is shown at the top
for k in [k for k in kids if k and k not in ids]: kids.setdefault("",[]).extend(kids.pop(k))
def key(c): return (c.get("order") if c.get("order") is not None else 1e18, (c.get("title") or "").lower())
def walk(pid,depth,seen):
    for c in sorted(kids.get(pid,[]),key=key):
        if c["id"] in seen: continue
        print("  "*depth+c["id"]+"  "+(c.get("title") or "")+("/" if c.get("folder") else "  [sheet]" if c.get("sheet") else ""))
        walk(c["id"],depth+1,seen|{c["id"]})
walk("",0,set())
' ;;
  page)     ensure_auth
            [ $# -gt 0 ] || { echo "usage: page <title> [under=D-012] [field=value ...]" >&2; exit 2; }
            title="$1"; shift
            call POST /api/items "$(merge "$(fields "$@")" "$(jobj "title=$(jenc "$title")")")" ;;
  folder)   ensure_auth
            [ $# -gt 0 ] || { echo "usage: folder <name> [under=D-012]" >&2; exit 2; }
            name="$1"; shift
            call POST /api/items "$(merge "$(fields "$@")" "$(jobj "title=$(jenc "$name")" "folder=true")")" ;;
  sheet)    ensure_auth
            [ $# -gt 0 ] || { echo "usage: sheet <title> [under=D-012] [body=@file.csv] [field=value ...]" >&2; exit 2; }
            title="$1"; shift
            call POST /api/items "$(merge "$(merge '{"body":""}' "$(fields "$@")")" "$(jobj "title=$(jenc "$title")" "sheet=true")")" ;;
  move)     ensure_auth
            id="$(upper "$1")"; shift
            rev="$(rev_of "$id")"
            body="$(jobj "rev=$(jenc "$rev")")"
            for kv in "$@"; do case "$kv" in
              under=top) body="$(merge "$body" '{"part_of":null}')" ;;
              under=*)   body="$(merge "$body" "$(jobj "part_of=$(jenc "$(upper "${kv#*=}")")")")" ;;
              after=*)   body="$(merge "$body" "$(jobj "after=$(jenc "$(upper "${kv#*=}")")")")" ;;
              before=*)  body="$(merge "$body" "$(jobj "before=$(jenc "$(upper "${kv#*=}")")")")" ;;
              first)     body="$(merge "$body" '{"first":true}')" ;;
            esac; done
            call PUT "/api/items/$id/move" "$body" ;;
  archive)  ensure_auth; call POST "/api/items/$(upper "$1")/cold" '{}' ;;
  delete)   ensure_auth; [ $# -gt 0 ] || { echo "usage: delete <id>" >&2; exit 2; }
            call POST "/api/items/$(upper "$1")/trash" '{}' ;;
  restore)  ensure_auth; [ $# -gt 0 ] || { echo "usage: restore <id>" >&2; exit 2; }
            call POST "/api/items/$(upper "$1")/restore" '{}' ;;
  upload)   ensure_auth
            [ $# -gt 0 ] || { echo "usage: upload <file> [attach=T-118|D-012] [home=<slug>] [title=...]" >&2; exit 2; }
            file="$1"; shift
            [ -f "$file" ] || { echo "no such file: $file" >&2; exit 2; }
            attach=""; home=""; utitle=""
            for kv in "$@"; do case "$kv" in
              attach=*) attach="$(upper "${kv#*=}")" ;;
              home=*)   home="${kv#*=}" ;;
              title=*)  utitle="${kv#*=}" ;;
            esac; done
            case "$attach" in D-*) ;; *) [ -n "$home" ] || { echo "home=<slug> is needed unless attach=D-... is given" >&2; exit 2; } ;; esac
            ctype="$(file --mime-type -b "$file" 2>/dev/null || true)"; [ -n "$ctype" ] || ctype=application/octet-stream
            q="$(python3 -c 'import urllib.parse,sys
a=sys.argv[1:]
print(urllib.parse.urlencode({k:v for k,v in zip(("home","title","name","attachTo"),a) if v}))' "$home" "$utitle" "$(basename "$file")" "$attach")"
            if [ -n "$TOKEN" ]; then auth=(-H "Authorization: Bearer $TOKEN"); else auth=(-b "$JAR"); fi
            answer "$("${CURL[@]}" "${auth[@]}" -w $'\n%{http_code}' -X POST "$URL/api/media?$q" -H "Content-Type: $ctype" --data-binary "@$file")" ;;
  comments) ensure_auth; call GET "/api/comments/$(upper "$1")" ;;
  comment)  ensure_auth; id="$(upper "$1")"; shift; call POST /api/comments "$(jobj "on=$(jenc "$id")" "text=$(jenc "$*")")" ;;
  reply)    ensure_auth; id="$(upper "$1")"; shift; call POST "/api/comments/$id/reply" "$(jobj "text=$(jenc "$*")")" ;;
  resolve)  ensure_auth; call POST "/api/comments/$(upper "$1")/resolve" '{}' ;;
  edit)     ensure_auth
            id="$(upper "$1")"; shift
            [ $# -gt 0 ] || { echo "usage: edit <id> field=value ...  (title|summary|labels|layout|cols|body|note|reason)" >&2; exit 2; }
            rev="$(rev_of "$id")"
            call PUT "/api/items/$id" "$(merge "$(fields "$@")" "$(jobj "rev=$(jenc "$rev")")")" ;;
  attach)   ensure_auth; call POST /api/links/attach "$(jobj "target=$(jenc "$(upper "$1")")" "item=$(jenc "$(upper "$2")")")" ;;
  detach)   ensure_auth; call POST /api/links/detach "$(jobj "target=$(jenc "$(upper "$1")")" "item=$(jenc "$(upper "$2")")")" ;;
  raw)      ensure_auth; call "$1" "$2" "${3:-}" ;;
  *)        echo "unknown command: $cmd (see the header for usage)" >&2; exit 2 ;;
esac
echo
