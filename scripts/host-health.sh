#!/usr/bin/env bash
# host-health.sh — Simple disk usage monitoring with alerting
#
# Purpose
#   Check disk usage for critical filesystem paths and:
#   - log critical conditions
#   - send alerts via pushover.sh
#   - optionally report status to Uptime Kuma push monitors
#
# Intended use
#   Run as a scheduled job (e.g. via cron) on a host:
#
#     */5 * * * * root /path/to/host-health.sh
#
#   The script exits:
#     0 → all paths below threshold (healthy)
#     1 → one or more paths exceeded threshold (failure)
#
# Configuration
#   Threshold (percentage):
#
#     export THRESHOLD=85
#
#   Defaults to 85% if not set.
#
#   Paths to check:
#
#     CRITICAL_PATHS=(
#       /
#       /var
#       /tmp
#     )
#
#   Adjust this list for your system.
#
# Pushover integration
#   This script depends on pushover.sh for:
#   - logging
#   - error trapping
#   - notifications
#
#   The pushover helper must be available:
#
#     source ./pushover.sh
#
#   Ensure its required environment (.pushover.env) is configured.
#
# Uptime Kuma integration
#   Optional push-based monitoring using two URLs:
#
#     HOST_HEALTH_PUSH_URL_UP="..."
#     HOST_HEALTH_PUSH_URL_DOWN="..."
#
#   These should be defined in a secrets file (see below).
#
#   Behavior:
#   - success → sends request to UP URL
#   - failure → sends request to DOWN URL
#
# Secrets file
#   By default this script loads:
#
#     ./.uptime-kuma.env
#
#   Override with:
#
#     export UPTIME_KUMA_SECRETS_FILE=/path/to/.uptime-kuma.env
#
#   The file must:
#   - have permission mode 600
#   - contain valid shell variable assignments
#
#   Example:
#
#     HOST_HEALTH_PUSH_URL_UP="http://...&status=up"
#     HOST_HEALTH_PUSH_URL_DOWN="http://...&status=down"
#
# Behavior details
#   - Each filesystem target is checked only once (deduplicated mounts)
#   - Missing paths are skipped silently
#   - Only critical conditions are logged
#   - On failure, at least one path exceeded the threshold
#   - On success, no output is produced unless logging is added upstream
#
# Requirements
#   - Bash
#   - df (POSIX format support: df -P)
#   - awk
#   - curl (for Uptime Kuma integration)
#
# Notes
#   - Intended for Linux systems
#   - Safe to run frequently (e.g. every 5 minutes)
#   - Designed to integrate with monitoring/alerting pipelines
set -Eeuo pipefail

THRESHOLD="${THRESHOLD:-85}"

# Load pushover
source ./pushover.sh  # Change the path to where you have stored the script
o11y_capture_stderr
o11y_set_trap

SECRETS_FILE="${UPTIME_KUMA_SECRETS_FILE:-./.uptime-kuma.env}"

# Verify permissions on the secrets file
ERROR_MSG="Secrets file permission check failed: $SECRETS_FILE"
o11y_check_file_permissions "$SECRETS_FILE" 600 || exit 1

# Load the secrets file
source "$SECRETS_FILE"

# Sourced from the secrets file
PUSH_URL_UP="${HOST_HEALTH_PUSH_URL_UP:-}"
PUSH_URL_DOWN="${HOST_HEALTH_PUSH_URL_DOWN:-}"

CRITICAL_PATHS=(
  /
  /var
  /tmp
)

get_df_line() {
  local path="$1"
  [[ -e "$path" ]] || return 1
  df -P "$path" | awk 'NR==2'
}

FAIL=0
SEEN_TARGETS=()

already_seen() {
  local target="$1"
  local seen
  for seen in "${SEEN_TARGETS[@]:-}"; do
    [[ "$seen" == "$target" ]] && return 0
  done
  return 1
}

process_path() {
  local path="$1"
  local df_line source usage target

  df_line="$(get_df_line "$path")" || return 0

  source="$(awk '{print $1}' <<< "$df_line")"
  usage="$(awk '{gsub("%","",$5); print $5}' <<< "$df_line")"
  target="$(awk '{print $6}' <<< "$df_line")"

  if already_seen "$target"; then
    return 0
  fi

  SEEN_TARGETS+=("$target")

  if (( usage >= THRESHOLD )); then
    log "CRITICAL: ${target} on ${source} at ${usage}%"
    return 1
  fi

  return 0
}

for path in "${CRITICAL_PATHS[@]}"; do
  process_path "$path" || FAIL=1
done

if (( FAIL )); then
  if [[ -n "$PUSH_URL_DOWN" ]]; then
    curl -fsS -o /dev/null "$PUSH_URL_DOWN" || true
  fi
  exit 1
else
  if [[ -n "$PUSH_URL_UP" ]]; then
    curl -fsS -o /dev/null "$PUSH_URL_UP" || true
  fi
  exit 0
fi
