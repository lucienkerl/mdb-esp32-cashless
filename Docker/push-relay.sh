#!/usr/bin/env bash
set -euo pipefail

# ═══════════════════════════════════════════════════════════════════════════════
# VMflow Push Relay — app push without your own Apple/Firebase keys
#
# The store apps (iOS/Android) can only be reached through Apple's and
# Google's push services with the publisher's keys. The VMflow Push Relay
# holds those keys and forwards pushes for self-hosted servers. Every push is
# encrypted on this server for the one phone it goes to; the relay cannot
# read it. Full write-up: docs/push-relay.md
#
#   bash push-relay.sh register   sign this server up (creates a key, proves the URL)
#   bash push-relay.sh status     what the relay says about this server
#   bash push-relay.sh verify     retry the ownership check (after fixing DNS/proxy)
#   bash push-relay.sh rotate     replace the signing key
#   bash push-relay.sh recover    the key is lost: prove the URL again with a new key
#   bash push-relay.sh leave      sign off from the relay and stop using it
#
# Options: --yes (no questions; accepts the relay's terms), --email ADDRESS,
#          --name NAME, --relay URL
# Run from the Docker/ directory (or anywhere; the script finds its .env).
# ═══════════════════════════════════════════════════════════════════════════════

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
info()    { echo -e "  ${CYAN}ℹ${NC}  $1"; }
success() { echo -e "  ${GREEN}✔${NC}  $1"; }
warn()    { echo -e "  ${YELLOW}⚠${NC}  $1"; }
error()   { echo -e "  ${RED}✖${NC}  $1" >&2; exit 1; }

CMD="${1:-}"; [ $# -gt 0 ] && shift
ASSUME_YES=false; EMAIL=""; NAME=""; RELAY_OVERRIDE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --yes|-y)   ASSUME_YES=true ;;
        --email)    EMAIL="${2:-}"; shift ;;
        --email=*)  EMAIL="${1#--email=}" ;;
        --name)     NAME="${2:-}"; shift ;;
        --name=*)   NAME="${1#--name=}" ;;
        --relay)    RELAY_OVERRIDE="${2:-}"; shift ;;
        --relay=*)  RELAY_OVERRIDE="${1#--relay=}" ;;
        *) error "Unknown option: $1" ;;
    esac
    shift
done

[ -f .env ] || error ".env not found. Run setup.sh first."
for bin in openssl curl; do command -v "$bin" >/dev/null || error "$bin is required"; done
command -v jq >/dev/null || error "jq is required (apt install jq)"

# Read single values from .env without sourcing it (multi-line values like
# FCM_SERVICE_ACCOUNT_JSON would break `source`).
env_get() {
    awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2); gsub(/^"|"$/, "", v); print v; exit }' .env
}
# Set KEY=VALUE in .env (replace the line or append). Values are base64/ids/urls.
env_set() {
    local key="$1" value="$2" tmp
    tmp="$(mktemp)"
    if grep -q "^${key}=" .env; then
        K="$key" V="$value" awk 'index($0, ENVIRON["K"] "=") == 1 { print ENVIRON["K"] "=" ENVIRON["V"]; next } { print }' .env > "$tmp"
    else
        cp .env "$tmp"; printf '%s=%s\n' "$key" "$value" >> "$tmp"
    fi
    cat "$tmp" > .env; rm -f "$tmp"   # keep the file's owner and mode
}

RELAY_URL="${RELAY_OVERRIDE:-$(env_get PUSH_RELAY_URL)}"
RELAY_URL="${RELAY_URL:-https://push-vmflow.kerl-handel.de}"; RELAY_URL="${RELAY_URL%/}"
SERVER_URL="$(env_get SUPABASE_PUBLIC_URL)"; SERVER_URL="${SERVER_URL:-$(env_get API_EXTERNAL_URL)}"; SERVER_URL="${SERVER_URL%/}"
SERVER_ID="$(env_get PUSH_RELAY_SERVER_ID)"
PRIVATE_KEY="$(env_get PUSH_RELAY_PRIVATE_KEY)"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
b64url_decode() { local s; s="$(tr '_-' '/+')"; while [ $(( ${#s} % 4 )) -ne 0 ]; do s="$s="; done; printf '%s' "$s" | openssl base64 -d -A; }

# A key in .env is PKCS#8 DER, base64url — what the edge functions import.
new_key() { openssl genpkey -algorithm ed25519 -outform DER 2>/dev/null | b64url; }
key_pem() { printf '%s' "$1" | b64url_decode > "$WORK/k.der"; openssl pkey -inform DER -in "$WORK/k.der" -out "$WORK/k.pem" 2>/dev/null; echo "$WORK/k.pem"; }
public_of() { local pem; pem="$(key_pem "$1")"; openssl pkey -in "$pem" -pubout -outform DER 2>/dev/null | tail -c 32 | b64url; }
sign_with() { local pem; pem="$(key_pem "$1")"; printf '%s' "$2" > "$WORK/msg"; openssl pkeyutl -sign -rawin -inkey "$pem" -in "$WORK/msg" | b64url; }

# Signed request (docs/api.md in the relay): METHOD\npath\nts\nsha256(body)
relay_call() {
    local method="$1" path="$2" body="${3:-}" ts hash sig
    ts="$(date +%s)"
    hash="$(printf '%s' "$body" | openssl dgst -sha256 -r | cut -d' ' -f1)"
    sig="$(sign_with "$PRIVATE_KEY" "$(printf '%s\n%s\n%s\n%s' "$method" "$path" "$ts" "$hash")")"
    curl -sS -X "$method" "${RELAY_URL}${path}" \
        -H 'content-type: application/json' \
        -H "authorization: VMflow-Sig server=${SERVER_ID}, ts=${ts}, sig=${sig}" \
        ${body:+--data-binary "$body"} -w '\n%{http_code}'
}
plain_call() { curl -sS -X "$1" "${RELAY_URL}$2" -H 'content-type: application/json' ${3:+--data-binary "$3"} -w '\n%{http_code}'; }
http_code() { tail -n1 <<<"$1"; }
http_body() { sed '$d' <<<"$1"; }
relay_error() { http_body "$1" | jq -r '.error | "\(.code // "error"): \(.message // "")\(if .reason then " (" + .reason + ")" else "" end)"' 2>/dev/null || http_body "$1"; }

# Edge functions read the environment only when the container is created.
reload_functions() {
    info "Restarting the edge functions with the new settings..."
    docker compose up -d --no-deps functions >/dev/null 2>&1 || docker compose up -d --no-deps functions
    local i
    for i in $(seq 1 30); do
        code="$(curl -s -o /dev/null -w '%{http_code}' "${SERVER_URL}/functions/v1/push-relay-challenge?server_id=srv_selftest&nonce=selftestselftestselftest" || true)"
        case "$code" in 200|409) return 0 ;; esac
        sleep 2
    done
    warn "${SERVER_URL}/functions/v1/push-relay-challenge does not answer yet (HTTP ${code:-?})."
    warn "The relay must reach exactly this URL from the internet."
}

print_status() {
    local body="$1"
    jq -r '"  Server:   \(.name) (\(.server_id))",
           "  URL:      \(.url)",
           "  Status:   \(.status)\(if .pending_reason then " – " + .pending_reason else "" end)\(if .block_reason then " – " + .block_reason else "" end)",
           "  Limits:   \(.limits.per_hour)/hour, \(.limits.per_day)/day, \(.limits.max_devices) devices (\(.tier))",
           "  Today:    \(.usage.day) pushes, \(.usage.limited_today) over the limit",
           "  Devices:  \(.devices)"' <<<"$body"
}

explain_pending() {
    case "$1" in
        challenge_unreachable*|challenge_http_*)
            warn "The relay could not reach ${SERVER_URL}/functions/v1/push-relay-challenge."
            warn "Check that this URL is reachable from the internet (DNS, reverse proxy, firewall),"
            warn "then run: bash push-relay.sh verify" ;;
        challenge_bad_*)
            warn "The server answered the check with a different key. Did the functions restart?"
            warn "Run: docker compose up -d functions && bash push-relay.sh verify" ;;
        manual_approval)
            info "The relay operator approves new servers by hand at the moment. Nothing to do; check with: bash push-relay.sh status" ;;
    esac
}

confirm() {
    $ASSUME_YES && return 0
    [ -t 0 ] || return 1
    local a; read -r -p "  $1 [Y/n] " a; [[ -z "$a" || "$a" =~ ^[YyJj] ]]
}

cmd_register() {
    [ -n "$SERVER_URL" ] || error "SUPABASE_PUBLIC_URL is not set in .env"
    case "$SERVER_URL" in
        https://*) ;;
        *) error "The relay needs a public https:// address; SUPABASE_PUBLIC_URL is ${SERVER_URL}" ;;
    esac
    if [ -n "$SERVER_ID" ] && [ -n "$PRIVATE_KEY" ]; then
        info "Already registered as ${SERVER_ID}."; cmd_status; return
    fi

    local relay_info; relay_info="$(plain_call GET /v1/info)"
    [ "$(http_code "$relay_info")" = 200 ] || error "Relay ${RELAY_URL} is not reachable."
    relay_info="$(http_body "$relay_info")"
    [ "$(jq -r .registration_mode <<<"$relay_info")" = closed ] && error "The relay does not accept new servers at the moment."

    echo
    echo -e "  ${BOLD}VMflow Push Relay${NC} – ${RELAY_URL}"
    echo "  Push for the iOS/Android apps without your own Apple/Firebase keys."
    echo "  Pushes are encrypted on this server; the relay only sees which device and when."
    echo "  Terms: $(jq -r .terms_url <<<"$relay_info")"
    echo
    confirm "Accept the terms and register ${SERVER_URL}?" || { info "Not registered."; return 1; }

    if [ -z "$EMAIL" ]; then
        local guess; guess="$(env_get VAPID_SUBJECT)"; guess="${guess#mailto:}"
        if ! $ASSUME_YES && [ -t 0 ]; then
            read -r -p "  Contact email for the relay operator [${guess}]: " EMAIL
        fi
        EMAIL="${EMAIL:-$guess}"
    fi
    [[ "$EMAIL" == *@*.* ]] || error "A contact email is required (--email you@example.com)"
    NAME="${NAME:-${SERVER_URL#https://}}"

    # 1. Key in .env first: the relay checks it right away through
    #    /functions/v1/push-relay-challenge, so the functions must know it.
    PRIVATE_KEY="$(new_key)"
    env_set PUSH_RELAY_URL "$RELAY_URL"
    env_set PUSH_RELAY_PRIVATE_KEY "$PRIVATE_KEY"
    env_set PUSH_RELAY_SERVER_ID ""
    env_set PUSH_RELAY_DISABLED false
    reload_functions

    # 2. Sign up.
    local version body resp
    version="$(git -C "$SCRIPT_DIR/.." describe --tags --always 2>/dev/null || echo unknown)"
    body="$(jq -cn --arg url "$SERVER_URL" --arg key "$(public_of "$PRIVATE_KEY")" --arg email "$EMAIL" \
        --arg name "$NAME" --arg version "$version" \
        '{url:$url, public_key:$key, contact_email:$email, name:$name, version:$version, accept_terms:true}')"
    resp="$(plain_call POST /v1/servers "$body")"
    case "$(http_code "$resp")" in
        200|201) ;;
        409) error "This URL is already registered with another key. If you lost the key: bash push-relay.sh recover" ;;
        *) error "Registration failed: $(relay_error "$resp")" ;;
    esac
    SERVER_ID="$(http_body "$resp" | jq -r .server_id)"

    # 3. Server id in .env, functions restart → pushes go out through the relay.
    env_set PUSH_RELAY_SERVER_ID "$SERVER_ID"
    reload_functions
    success "Registered as ${SERVER_ID}"
    print_status "$(http_body "$resp")"
    explain_pending "$(http_body "$resp" | jq -r '.pending_reason // ""')"
    echo
    info "The apps pick this up the next time they start; nothing to do on the phones."
    info "Keep PUSH_RELAY_PRIVATE_KEY in .env safe – it identifies this server at the relay."
}

need_registered() { [ -n "$SERVER_ID" ] && [ -n "$PRIVATE_KEY" ] || error "Not registered. Run: bash push-relay.sh register"; }

cmd_status() {
    need_registered
    local resp; resp="$(relay_call GET /v1/servers/me)"
    [ "$(http_code "$resp")" = 200 ] || error "$(relay_error "$resp")"
    print_status "$(http_body "$resp")"
    explain_pending "$(http_body "$resp" | jq -r '.pending_reason // ""')"
}

cmd_verify() {
    need_registered
    local resp; resp="$(relay_call POST /v1/servers/me/verify '{}')"
    [ "$(http_code "$resp")" = 200 ] || error "$(relay_error "$resp")"
    print_status "$(http_body "$resp")"
    explain_pending "$(http_body "$resp" | jq -r '.pending_reason // ""')"
}

cmd_rotate() {
    need_registered
    local new proof body resp
    new="$(new_key)"
    proof="$(sign_with "$new" "$(printf 'vmflow-push-relay-rotate\n%s' "$SERVER_ID")")"
    body="$(jq -cn --arg k "$(public_of "$new")" --arg p "$proof" '{new_public_key:$k, proof:$p}')"
    resp="$(relay_call POST /v1/servers/me/rotate "$body")"
    [ "$(http_code "$resp")" = 200 ] || error "Rotation failed: $(relay_error "$resp")"
    env_set PUSH_RELAY_PRIVATE_KEY "$new"; PRIVATE_KEY="$new"
    reload_functions
    success "New key active."
}

cmd_recover() {
    [ -n "$SERVER_URL" ] || error "SUPABASE_PUBLIC_URL is not set in .env"
    confirm "Replace the relay key of ${SERVER_URL} with a new one?" || return 1
    local new body resp
    new="$(new_key)"
    env_set PUSH_RELAY_PRIVATE_KEY "$new"; PRIVATE_KEY="$new"
    env_set PUSH_RELAY_DISABLED false
    reload_functions
    body="$(jq -cn --arg url "$SERVER_URL" --arg k "$(public_of "$new")" '{url:$url, public_key:$k}')"
    resp="$(plain_call POST /v1/servers/recover "$body")"
    [ "$(http_code "$resp")" = 200 ] || error "Recovery failed: $(relay_error "$resp")"
    SERVER_ID="$(http_body "$resp" | jq -r .server_id)"
    env_set PUSH_RELAY_SERVER_ID "$SERVER_ID"
    reload_functions
    success "Recovered ${SERVER_ID} with a new key."
}

cmd_leave() {
    confirm "Sign this server off from the relay? App pushes stop unless you have your own keys." || return 1
    if [ -n "$SERVER_ID" ] && [ -n "$PRIVATE_KEY" ]; then
        local resp; resp="$(relay_call DELETE /v1/servers/me)"
        [ "$(http_code "$resp")" = 200 ] || warn "The relay answered: $(relay_error "$resp") – removing the local settings anyway."
    fi
    env_set PUSH_RELAY_SERVER_ID ""
    env_set PUSH_RELAY_PRIVATE_KEY ""
    env_set PUSH_RELAY_DISABLED true
    reload_functions
    success "This server no longer uses the push relay (update.sh will not ask again)."
}

case "$CMD" in
    register) cmd_register ;;
    status)   cmd_status ;;
    verify)   cmd_verify ;;
    rotate)   cmd_rotate ;;
    recover)  cmd_recover ;;
    leave|disable) cmd_leave ;;
    *) sed -n '4,22p' "$0" | sed 's/^# \{0,1\}//'; [ -z "$CMD" ] || exit 1 ;;
esac
