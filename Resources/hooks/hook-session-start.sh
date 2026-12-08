#!/bin/bash
INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id')
STATUS_DIR="$HOME/.claude/agent-status"
mkdir -p "$STATUS_DIR"
chmod 700 "$STATUS_DIR"
STATUS_FILE="$STATUS_DIR/$SESSION_ID.json"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/hook-ensure-status.sh"
debug_log_input "SessionStart"

# Compaction fires SessionStart with source "compact" in the same process.
# Keep the existing status file so the compacting state, last message, and
# pre-compaction state survive for hook-post-compact.sh.
if [ "$(echo "$INPUT" | jq -r '.source // empty')" = "compact" ] && [ -f "$STATUS_FILE" ]; then
  debug_log_result
  exit 0
fi

CWD=$(echo "$INPUT" | jq -r '.cwd // empty')
AGENT_TYPE=$(echo "$INPUT" | jq -r '.agent_type // empty')
PID=$PPID
TTY_NAME=$(ps -o tty= -p "$PID" 2>/dev/null | tr -d ' ')
TTY=$([ -n "$TTY_NAME" ] && [ "$TTY_NAME" != "??" ] && echo "/dev/$TTY_NAME" || echo "")
TS=$(now_ms)
CMUX_WS="${CMUX_WORKSPACE_ID:-}"
CMUX_SF="${CMUX_SURFACE_ID:-}"
CMUX_SOCK="${CMUX_SOCKET_PATH:-}"
SUPERSET_WS="${SUPERSET_WORKSPACE_ID:-}"
SUPERSET_TERM="${SUPERSET_TERMINAL_ID:-}"

TMP=$(mktemp "${STATUS_FILE}.XXXXXX") || exit 1
chmod 600 "$TMP"

jq -n \
  --arg sid "$SESSION_ID" \
  --argjson pid "$PID" \
  --arg cwd "$CWD" \
  --arg agentType "$AGENT_TYPE" \
  --arg status "starting" \
  --arg tty "$TTY" \
  --arg cmuxWs "$CMUX_WS" \
  --arg cmuxSf "$CMUX_SF" \
  --arg cmuxSock "$CMUX_SOCK" \
  --arg supersetWs "$SUPERSET_WS" \
  --arg supersetTerm "$SUPERSET_TERM" \
  --argjson ts "$TS" \
  '{
    sessionId: $sid,
    pid: $pid,
    cwd: (if $cwd == "" then null else $cwd end),
    agentType: (if $agentType == "" then null else $agentType end),
    status: $status,
    lastMessage: null,
    lastToolUse: null,
    tty: (if $tty == "" then null else $tty end),
    cmuxWorkspace: (if $cmuxWs == "" then null else $cmuxWs end),
    cmuxSurface: (if $cmuxSf == "" then null else $cmuxSf end),
    cmuxSocketPath: (if $cmuxSock == "" then null else $cmuxSock end),
    supersetWorkspace: (if $supersetWs == "" then null else $supersetWs end),
    supersetTerminal: (if $supersetTerm == "" then null else $supersetTerm end),
    createdAt: $ts,
    updatedAt: $ts,
    statusChangedAt: $ts
  }' > "$TMP" && mv "$TMP" "$STATUS_FILE" || rm -f "$TMP"

debug_log_result
