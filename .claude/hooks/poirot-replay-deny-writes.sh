#!/usr/bin/env bash
# PreToolUse hook for the poirot-replay agent type (frontmatter hooks, matcher "*").
# Allow-list: only the names in poirot-replay-allow.txt pass. Every other input is denied.
# Fail closed: an unreadable allow-list, a missing jq, an empty tool name or unparseable
# input all deny. The 226-name write-tool inventory is documentation only (T-966 record).
set -uo pipefail
deny() {
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}
allow="$(dirname "$0")/poirot-replay-allow.txt"
[[ -r "$allow" ]] || deny "poirot-replay: allow-list unreadable. Denied (fail closed)."
tool=$(jq -r '.tool_name // ""' 2>/dev/null) || tool=""
[[ -n "$tool" ]] || deny "poirot-replay: tool name missing or unparseable. Denied (fail closed)."
grep -qxF -- "$tool" "$allow" || deny "poirot-replay: tool is not in the replay allow-list. Replay runs are read-only."
exit 0
