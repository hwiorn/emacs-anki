#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

EMACS_BIN="${EMACS_BIN:-emacs}"
SERVER_NAME="${EMACS_ANKI_SERVER_NAME:-emacs-anki-vanilla}"
SOCKET_DIR="${EMACS_ANKI_SERVER_DIR:-$REPO_ROOT/.run/vanilla-server}"
RUNTIME_HOME="${EMACS_ANKI_RUNTIME_HOME:-$REPO_ROOT/.run/vanilla-home}"
COLLECTION_PATH="${EMACS_ANKI_COLLECTION_PATH:-}"
AUTHINFO_FILE="${EMACS_ANKI_AUTHINFO_FILE:-}"
SOCKET_FILE="$SOCKET_DIR/$SERVER_NAME"

INIT_FILE="$RUNTIME_HOME/init.el"

mkdir -p "$SOCKET_DIR" "$RUNTIME_HOME"
chmod 700 "$SOCKET_DIR" "$RUNTIME_HOME"

if [[ -z "$COLLECTION_PATH" ]]; then
  COLLECTION_PATH="$RUNTIME_HOME/collection.anki2"
fi

write_init() {
  cat >"$INIT_FILE" <<EOF
(setq package-enable-at-startup nil)
(setq inhibit-startup-screen t)
(setq user-emacs-directory "$RUNTIME_HOME/")

;; Keep auth-source lookup predictable in -Q vanilla mode.
(setq auth-sources
      '(
        "~/.authinfo.gpg"
        "~/.authinfo"
        "~/.netrc"))

(require 'server)

(add-to-list 'load-path "$REPO_ROOT/lisp")
(require 'emacs-anki)

(setq emacs-anki-bridge-script "$REPO_ROOT/scripts/emacs_anki_bridge.py")
EOF

  if [[ -n "$COLLECTION_PATH" ]]; then
    cat >>"$INIT_FILE" <<EOF
(setq emacs-anki-collection-path "$COLLECTION_PATH")
EOF
  fi

  if [[ -n "$AUTHINFO_FILE" ]]; then
    cat >>"$INIT_FILE" <<EOF
(setq auth-sources (cons "$AUTHINFO_FILE" auth-sources))
EOF
  fi

  cat >>"$INIT_FILE" <<EOF

(setq server-name "$SERVER_NAME")
(setq server-socket-dir "$SOCKET_DIR")

(unless (server-running-p server-name)
  (server-start))

(add-hook 'emacs-startup-hook #'emacs-anki)

(message "emacs-anki vanilla server ready: %s" server-name)
EOF
}

print_usage() {
  cat <<EOF
Usage: scripts/run_vanilla.sh [open|start|stop|status|client|verify]

Commands:
  open    Launch vanilla Emacs UI and start server inside it (default)
  start   Start vanilla Emacs daemon with emacs-anki loaded
  stop    Stop daemon via emacsclient
  status  Check daemon connectivity
  client  Open emacsclient attached to daemon
  verify  Run non-interactive flow check via emacsclient eval

Environment:
  EMACS_BIN                 Emacs executable (default: emacs)
  EMACS_ANKI_SERVER_NAME    Server name/socket (default: emacs-anki-vanilla)
  EMACS_ANKI_SERVER_DIR     Directory containing server socket
  EMACS_ANKI_RUNTIME_HOME   Vanilla runtime home for this daemon
  EMACS_ANKI_COLLECTION_PATH Optional collection.anki2 path
  EMACS_ANKI_AUTHINFO_FILE  Optional explicit authinfo(.gpg) path
EOF
}

is_server_running() {
  emacsclient -s "$SOCKET_FILE" -a '' -e 't' >/dev/null 2>&1
}

start_server() {
  if is_server_running; then
    echo "Server already running: $SERVER_NAME"
    echo "Socket file: $SOCKET_FILE"
    return 0
  fi
  write_init
  "$EMACS_BIN" -Q --daemon="$SERVER_NAME" --load "$INIT_FILE"
  echo "Started server: $SERVER_NAME"
  echo "Socket file: $SOCKET_FILE"
  echo "Connect: emacsclient -s $SOCKET_FILE -a ''"
}

stop_server() {
  emacsclient -s "$SOCKET_FILE" -a '' -e '(kill-emacs)' >/dev/null
  echo "Stopped server: $SERVER_NAME"
}

status_server() {
  if is_server_running; then
    echo "Server is running: $SERVER_NAME"
    echo "Socket file: $SOCKET_FILE"
    exit 0
  fi
  echo "Server is not running: $SERVER_NAME"
  exit 1
}

open_emacs() {
  write_init
  if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    exec "$EMACS_BIN" -Q --load "$INIT_FILE"
  fi
  exec "$EMACS_BIN" -Q -nw --load "$INIT_FILE"
}

open_client() {
  start_server
  if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    emacsclient -s "$SOCKET_FILE" -a '' -c
  else
    emacsclient -s "$SOCKET_FILE" -a '' -t
  fi
}

verify_flow() {
  start_server
  emacsclient -s "$SOCKET_FILE" -a '' -e '(progn
    (emacs-anki)
    (emacs-anki-browser "")
    (and (get-buffer "*emacs-anki-decks*")
         (get-buffer "*emacs-anki-browser*")))'
}

COMMAND="${1:-open}"

case "$COMMAND" in
  open)
    open_emacs
    ;;
  start)
    start_server
    ;;
  stop)
    stop_server
    ;;
  status)
    status_server
    ;;
  client)
    open_client
    ;;
  verify)
    verify_flow
    ;;
  -h|--help|help)
    print_usage
    ;;
  *)
    echo "Unknown command: $COMMAND" >&2
    print_usage
    exit 2
    ;;
esac
