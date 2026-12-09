#!/bin/bash
INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id')
STATUS_DIR="$HOME/.claude/agent-status"
mkdir -p "$STATUS_DIR"
STATUS_FILE="$STATUS_DIR/$SESSION_ID.json"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/hook-ensure-status.sh"
debug_log_input "PreCompact"
resolve_agent_status_file
ensure_status_file

TS=$(now_ms)

# Save the state before compaction so hook-post-compact.sh can restore it.
# Background compaction runs while the session is idle and no Stop follows,
# so PostCompact cannot assume the session goes back to "working".
atomic_update "$STATUS_FILE" \
  --arg status "compacting" \
  --argjson ts "$TS" \
  '(if .status != $status then .preCompact = {status, waitReason, statusChangedAt} | .statusChangedAt = $ts else . end) | .status = $status | .updatedAt = $ts'

debug_log_result
