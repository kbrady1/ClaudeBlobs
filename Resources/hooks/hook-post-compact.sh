#!/bin/bash
INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id')
STATUS_DIR="$HOME/.claude/agent-status"
mkdir -p "$STATUS_DIR"
STATUS_FILE="$STATUS_DIR/$SESSION_ID.json"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/hook-ensure-status.sh"
debug_log_input "PostCompact"
resolve_agent_status_file
ensure_status_file

TS=$(now_ms)

# Restore the state saved by hook-pre-compact.sh. A background compaction
# returns an idle session to "waiting" with its original statusChangedAt, so
# the wait timer and Conductor fingerprint do not reset. A status other than
# "compacting" means a later hook already moved the session on; keep it.
atomic_update "$STATUS_FILE" \
  --argjson ts "$TS" \
  '(if .status != "compacting" then .
    elif .preCompact.status then .status = .preCompact.status | .waitReason = .preCompact.waitReason | .statusChangedAt = (.preCompact.statusChangedAt // $ts)
    else .status = "working" | .waitReason = null | .statusChangedAt = $ts end)
   | del(.preCompact) | .updatedAt = $ts'

debug_log_result
