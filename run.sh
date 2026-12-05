#!/usr/bin/env bash
# proxy-station: one command turns this machine into a SOCKS5 proxy.
#
# Usage:
#   bash run.sh [--port 1080] [--auth-user USER --auth-pass PASS]
#
# It starts a tiny SOCKS5 server (microsocks) on localhost, exposes it in
# the best way available, and prints the proxy address, for example:
#   PROXY=socks5://100.85.218.86:1080
#
# Exposure, in order of preference:
#   1. Tailscale: the proxy is served on the tailnet (private, no auth
#      needed). Requires Tailscale installed and logged in, or the
#      TAILSCALE_AUTHKEY env var to join the tailnet.
#   2. Public IP: the proxy is reachable on this machine's public IP, with
#      a randomly generated username/password (printed in the URL).
#   3. Localhost only: nothing can expose it; the proxy still runs and the
#      local URL is printed.
#
# Works on GitHub Codespaces, Google Colab, Google Cloud Shell, a VPS, or
# any Debian/Ubuntu-like Linux box. Re-running it is safe: it reuses a
# proxy that is already running instead of starting a second one.
set -u
PORT=1080
AUTH_USER=""
AUTH_PASS=""
FORCE_AUTH=0

while [ $# -gt 0 ]; do
  case "$1" in
    --port) PORT="$2"; shift 2 ;;
    --auth-user) AUTH_USER="$2"; shift 2 ;;
    --auth-pass) AUTH_PASS="$2"; shift 2 ;;
    --auth) FORCE_AUTH=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

log() { echo "[proxy-station] $*"; }
die() { echo "[proxy-station] ERROR: $*" >&2; exit 1; }

# sudo only when we are not root and sudo exists.
if [ "$(id -u)" -eq 0 ]; then SUDO=""; elif command -v sudo >/dev/null 2>&1; then SUDO="sudo"; else SUDO=""; fi

# Is something already listening on 127.0.0.1:$PORT ?
port_listening() {
  if command -v ss >/dev/null 2>&1; then
    ss -tln 2>/dev/null | grep -q "127.0.0.1:${PORT} "
  else
    (exec 3<>"/dev/tcp/127.0.0.1/${PORT}") 2>/dev/null
  fi
}

wait_for_port() {
  for _ in $(seq 1 20); do
    port_listening && return 0
    sleep 0.5
  done
  return 1
}

# ---- install microsocks -----------------------------------------------
install_microsocks() {
  if command -v microsocks >/dev/null 2>&1; then
    log "microsocks already installed ($(command -v microsocks))"
    return 0
  fi
  if command -v apt-get >/dev/null 2>&1; then
    log "installing microsocks via apt..."
    if $SUDO apt-get install -y microsocks >/tmp/proxy-station-apt.log 2>&1; then
      log "microsocks installed via apt"
      return 0
    fi
    log "apt install failed, updating package lists and retrying..."
    $SUDO apt-get update >/tmp/proxy-station-apt.log 2>&1
    if $SUDO apt-get install -y microsocks >/tmp/proxy-station-apt.log 2>&1; then
      log "microsocks installed via apt"
      return 0
    fi
  fi
  # Fallback: build from source (needs git, make, gcc).
  if command -v git >/dev/null 2>&1 && command -v make >/dev/null 2>&1 && command -v gcc >/dev/null 2>&1; then
    log "building microsocks from source..."
    tmp="$(mktemp -d)"
    if git clone -q https://github.com/rofl0r/microsocks "$tmp/microsocks" \
       && (cd "$tmp/microsocks" && make >/tmp/proxy-station-build.log 2>&1) \
       && $SUDO cp "$tmp/microsocks/microsocks" /usr/local/bin/microsocks; then
      rm -rf "$tmp"
      log "microsocks built and installed to /usr/local/bin/microsocks"
      return 0
    fi
    rm -rf "$tmp"
  fi
  die "could not install microsocks (no apt, or the build failed). See /tmp/proxy-station-apt.log"
}

# ---- tailscale ----------------------------------------------------------
# Prints the node's Tailscale IPv4 address, or nothing.
tailscale_ip() {
  command -v tailscale >/dev/null 2>&1 || return 1
  tailscale ip -4 2>/dev/null | head -1 | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'
}

# Try to bring Tailscale up (using TAILSCALE_AUTHKEY when set). Returns 0
# when the node has a Tailscale IP afterwards.
ensure_tailscale() {
  if [ -n "$(tailscale_ip)" ]; then
    log "Tailscale is already up ($(tailscale_ip))"
    return 0
  fi
  if ! command -v tailscale >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      log "installing tailscale via apt..."
      $SUDO apt-get install -y tailscale >/tmp/proxy-station-tailscale.log 2>&1 || true
    fi
  fi
  if ! command -v tailscale >/dev/null 2>&1; then
    log "tailscale is not installed; skipping Tailscale exposure"
    return 1
  fi
  if [ -n "${TAILSCALE_AUTHKEY:-}" ]; then
    log "joining the tailnet with TAILSCALE_AUTHKEY..."
    if $SUDO tailscale up --auth-key="$TAILSCALE_AUTHKEY" --ssh >/tmp/proxy-station-tailscale.log 2>&1; then
      [ -n "$(tailscale_ip)" ] && return 0
    fi
    log "tailscale up failed (see /tmp/proxy-station-tailscale.log)"
  else
    log "Tailscale is installed but not logged in and TAILSCALE_AUTHKEY is not set"
    log "  set TAILSCALE_AUTHKEY and re-run, or log in with: tailscale up"
  fi
  return 1
}

# ---- public IP ----------------------------------------------------------
public_ip() {
  curl -s --max-time 10 https://api.ipify.org 2>/dev/null \
    | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || true
}

random_password() {
  tr -dc 'a-zA-Z0-9' </dev/urandom | head -c 16
}

# ---- main ---------------------------------------------------------------
install_microsocks

MODE="local"
HOST="127.0.0.1"
if ensure_tailscale; then
  MODE="tailnet"
  HOST="$(tailscale_ip)"
else
  PUB="$(public_ip)"
  if [ -n "$PUB" ]; then
    MODE="public"
    HOST="$PUB"
  fi
fi

# Auth: required on a public IP, off on the private tailnet/localhost,
# unless the user asked for it or supplied credentials.
USE_AUTH=0
if [ "$MODE" = "public" ] || [ "$FORCE_AUTH" -eq 1 ] \
   || [ -n "$AUTH_USER" ] || [ -n "$AUTH_PASS" ]; then
  USE_AUTH=1
fi
if [ "$USE_AUTH" -eq 1 ]; then
  [ -z "$AUTH_USER" ] && AUTH_USER="proxy"
  [ -z "$AUTH_PASS" ] && AUTH_PASS="$(random_password)"
  AUTH_ARGS="-u $AUTH_USER -P $AUTH_PASS"
else
  AUTH_ARGS=""
fi

if port_listening; then
  log "a proxy is already listening on 127.0.0.1:${PORT}; reusing it"
else
  log "starting microsocks on 127.0.0.1:${PORT}${AUTH_ARGS:+ (with auth)}..."
  # shellcheck disable=SC2086
  setsid microsocks -i 127.0.0.1 -p "$PORT" $AUTH_ARGS \
    </dev/null >/tmp/microsocks.log 2>&1 &
  wait_for_port || die "microsocks did not start (see /tmp/microsocks.log)"
fi

if [ "$MODE" = "tailnet" ]; then
  log "exposing the proxy on the tailnet via tailscale serve..."
  $SUDO tailscale serve --bg --tcp "$PORT" "tcp://127.0.0.1:${PORT}" \
    >/tmp/proxy-station-serve.log 2>&1 || \
    log "tailscale serve returned non-zero (it may already be configured; continuing)"
fi

# ---- print the proxy -----------------------------------------------------
if [ "$USE_AUTH" -eq 1 ]; then
  PROXY="socks5://${AUTH_USER}:${AUTH_PASS}@${HOST}:${PORT}"
else
  PROXY="socks5://${HOST}:${PORT}"
fi
echo "$PROXY" > proxy.txt
echo
echo "PROXY=${PROXY}"
echo
case "$MODE" in
  tailnet)
    log "mode: tailnet (private). Use this proxy from any device on the same tailnet."
    ;;
  public)
    log "mode: public IP. Anyone on the internet can reach this proxy, but it requires the username/password above."
    log "Make sure port ${PORT} is open in this machine's firewall."
    ;;
  local)
    log "mode: localhost only. Nothing could expose this proxy, so it is reachable only on this machine."
    log "Set TAILSCALE_AUTHKEY and re-run to expose it on a tailnet."
    ;;
esac

# ---- verify it works ------------------------------------------------------
# Test the SOCKS5 server itself on localhost (connecting to our own
# Tailscale IP from this machine does not work reliably in userspace mode,
# so the tailnet exposure is checked separately below).
log "verifying the proxy (fetching this machine's exit IP through it)..."
EXIT_IP="$(curl -s --max-time 20 --socks5-hostname "127.0.0.1:${PORT}" \
  ${AUTH_USER:+--proxy-user "${AUTH_USER}:${AUTH_PASS}"} \
  https://api.ipify.org 2>/dev/null || true)"
if [ -n "$EXIT_IP" ]; then
  log "proxy works. Exit IP: ${EXIT_IP}"
else
  log "WARNING: the proxy did not answer the check. It may still work; test it with:"
  log "  curl --socks5-hostname 127.0.0.1:${PORT} https://api.ipify.org"
fi
if [ "$MODE" = "tailnet" ]; then
  if tailscale serve status 2>/dev/null | grep -q ":${PORT}"; then
    log "tailscale serve is exposing port ${PORT} on the tailnet."
  else
    log "WARNING: tailscale serve does not show port ${PORT}; the proxy may not be reachable on the tailnet yet."
  fi
fi
