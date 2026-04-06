#!/usr/bin/env bash
# pushover.sh — Pushover notification and error-handling helpers
#
# Purpose
#   Reusable Bash helpers for:
#   - sending Pushover notifications
#   - logging timestamped messages
#   - capturing stderr
#   - sending an automatic alert when a script exits with an error
#
# Intended use
#   Source this file from another Bash script:
#
#     source /path/to/pushover.sh
#
#   Then optionally enable the built-in error trap:
#
#     set -Eeuo pipefail
#     o11y_capture_stderr      # optional, but recommended
#     o11y_set_trap
#
# Secrets file
#   By default this library loads credentials from:
#
#     ./.pushover.env
#
#   You can override that path with:
#
#     export PUSHOVER_SECRETS_FILE=/path/to/.pushover.env
#
#   The secrets file must:
#   - exist
#   - be readable by the current user
#   - have permission mode 600
#   - contain valid shell variable assignments, for example:
#
#     PUSHOVER_APP_TOKEN="your-app-token"
#     PUSHOVER_USER_KEY="your-user-key"
#
#   Important:
#   - quote values that contain special characters
#   - the file is sourced by Bash, so it must be valid shell syntax
#
# Common usage pattern
#   Example:
#
#     #!/usr/bin/env bash
#     set -Eeuo pipefail
#     source /path/to/pushover.sh
#     o11y_capture_stderr
#     o11y_set_trap
#
#     ERROR_MSG="Backup failed"
#
#     log "Starting backup"
#     ./run-backup.sh
#     log "Backup completed successfully"
#
# Error handling
#   If o11y_set_trap is enabled:
#   - any command that exits non-zero will trigger the ERR trap
#   - the trap sends a Pushover alert
#   - the alert includes:
#       - the script name
#       - the failing command
#       - the line number
#       - the last captured stderr output, if available
#
#   To add context to the alert, set:
#
#     ERROR_MSG="Short human-readable explanation"
#
#   before running a command that may fail.
#
# Logging helpers
#   Available helper functions:
#
#     log "Message"
#       Print a timestamped message to stdout
#
#     notify_info "Title" "Message"
#     notify_warn "Title" "Message"
#     notify_error "Title" "Message"
#     notify_critical "Title" "Message"
#       Log a message and send a Pushover notification
#
#     pushover_send "Title" "Message" [priority]
#       Send a Pushover notification directly
#
# Controlled failures vs script errors
#   Use the trap for unexpected script errors.
#
#   For expected or controlled conditions, send a notification yourself,
#   then exit or return explicitly, for example:
#
#     notify_warn "Disk check" "Disk usage is high"
#     exit 0
#
#   In sourced helper code, prefer:
#
#     return 1
#
#   instead of:
#
#     exit 1
#
# Direct execution
#   This file can also be executed directly for testing:
#
#     ./pushover.sh "Title" "Message" [priority]
#
# Requirements
#   - Bash
#   - curl
#   - stat with GNU-style '-c' support
#
# Notes
#   - This library is intended for Linux systems
#   - It is safe to source in other scripts
#   - Shell options such as 'set -Eeuo pipefail' are not enabled automatically;
#     the calling script remains in control

# Used to capture stderr
O11Y_GLOBAL_ERR_FILE=""

# ==================== Observability helpers ====================

o11y_capture_stderr() {
    # Optional: global fallback capture (still useful sometimes)
    O11Y_GLOBAL_ERR_FILE="$(mktemp --tmpdir o11y_global_err_XXXXXX)"
    exec 2> >(tee -a "$O11Y_GLOBAL_ERR_FILE" >&2)
}

o11y_cleanup() {
    trap - ERR EXIT
    rm -f "${O11Y_GLOBAL_ERR_FILE:-}" 2>/dev/null || true
}

o11y_handle_err() {
    local script="${BASH_SOURCE[1]:-$0}"
        
    local short_cmd="${BASH_COMMAND:0:30}"
    [[ ${#BASH_COMMAND} -gt 70 ]] && short_cmd+="..."
    
    local msg=""
    [[ -n "${ERROR_MSG:-}" ]] && msg="${ERROR_MSG}"$'\n'

    local err=""
    if [[ -n "${O11Y_GLOBAL_ERR_FILE:-}" && -s "${O11Y_GLOBAL_ERR_FILE}" ]]; then
        err="$(tail -n 15 "$O11Y_GLOBAL_ERR_FILE" 2>/dev/null || cat "$O11Y_GLOBAL_ERR_FILE" 2>/dev/null)"
    fi

    notify_error "Script FAILED" \
    "${msg}"$'\n'"Script: ${script}"$'\n\n'"Error: ${err}"$'\n\n'"Line ${BASH_LINENO[0]}: ${short_cmd}"
}

# Sets the correct trap
o11y_set_trap() {
    set -o errexit -o pipefail -o errtrace -o nounset
    trap 'o11y_handle_err; o11y_cleanup' ERR
    trap 'o11y_cleanup' EXIT
}

o11y_check_file_permissions() {
  local file="$1"
  local expected="$2"
  local context="${3:-}"
  local actual

  if [[ ! -f "$file" ]]; then
    ERROR_MSG="${context:+$context$'\n'}Error: File not found: $file."
    return 1
  fi

  actual="$(stat -c '%a' "$file")" || {
    ERROR_MSG="${context:+$context$'\n'}Could not read permissions for $file."
    return 1
  }

  if [[ "$actual" != "$expected" ]]; then
    local err="File $file has insecure permissions ($actual), expected $expected."
    ERROR_MSG="${context:+$context$'\n'}$err"
    echo "Error: $err" >&2
    return 1
  fi
}

o11y_require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    ERROR_MSG="Missing required command: $1"
    return 1
  }
}

o11y_get_hostname() {
  hostname -s 2>/dev/null || hostname 2>/dev/null || echo "unknown-host"
}

# --- Pushover init and setup  ---------------------------------

o11y_pushover_init() {
  local secrets_file="${PUSHOVER_SECRETS_FILE:-./.pushover.env}"

  o11y_check_file_permissions "$secrets_file" 600 || return 1

  # shellcheck disable=SC1090
  source "$secrets_file"

  : "${PUSHOVER_APP_TOKEN:?PUSHOVER_APP_TOKEN is not set}"
  : "${PUSHOVER_USER_KEY:?PUSHOVER_USER_KEY is not set}"

  PUSHOVER_HOSTNAME_SHORT="$(o11y_get_hostname)"
  PUSHOVER_INITIALIZED=1
}

o11y_pushover_ensure_init() {
  if [[ "${PUSHOVER_INITIALIZED:-0}" != "1" ]]; then
    o11y_pushover_init || return 1
  fi
}

o11y_priority_emoji() {
  case "$1" in
    -2) echo "🔕" ;;
    -1) echo "ℹ️" ;;
     0) echo "⚠️" ;;
     1) echo "❗" ;;
     2) echo "🚨" ;;
     *) echo "ℹ️" ;;
  esac
}

# --- Pushover send a notification -----------------------------

pushover_send() {
  o11y_pushover_ensure_init || return 1

  local title="$1"
  local message="$2"
  local priority="${3:-0}"   # -2 to 2
  local emoji="$(o11y_priority_emoji "$priority")"
  local full_title

  full_title="${emoji} [${PUSHOVER_HOSTNAME_SHORT}] $title"

  if [[ "$priority" == "2" ]]; then
    curl -fsS \
      -F "token=$PUSHOVER_APP_TOKEN" \
      -F "user=$PUSHOVER_USER_KEY" \
      -F "title=$full_title" \
      -F "message=$message" \
      -F "priority=2" \
      -F "retry=60" \
      -F "expire=3600" \
      https://api.pushover.net/1/messages.json > /dev/null
  else
    curl -fsS \
      -F "token=$PUSHOVER_APP_TOKEN" \
      -F "user=$PUSHOVER_USER_KEY" \
      -F "title=$full_title" \
      -F "message=$message" \
      -F "priority=$priority" \
      https://api.pushover.net/1/messages.json > /dev/null
  fi
}

# --- Convenience wrappers ------------------------------------

# Log only
log() {
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  echo "[$ts] $*"
}

# Log and send a push notification
log_and_notify() {
  local title="$1"
  local message="$2"
  local priority="${3:-0}"
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  echo "[$ts] ${message//$'\n'/ - }"
  pushover_send "$title" "$message" "$priority"
}

# Severity based convenience wrappers
notify_silent() {
  log_and_notify "$1" "$2" -2
}

notify_info() {
  log_and_notify "$1" "$2" -1
}

notify_warn() {
  log_and_notify "$1" "$2" 0
}

notify_error() {
  log_and_notify "$1" "$2" 1
}

notify_critical() {
  log_and_notify "$1" "$2" 2
}

# If the script is executed directly (not sourced), run CLI mode
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  TITLE="${1:-Pushover}"
  MESSAGE="${2:-No message provided}"
  PRIORITY="${3:-0}"

  if ! pushover_send "$TITLE" "$MESSAGE" "$PRIORITY"; then
    echo "Failed to send pushover notification" >&2
    exit 1
  fi
fi
