#!/usr/bin/env bash
# PreToolUse hook for the Poirot brief guard (T-1056, hardened in T-1062).
# Matcher: Read|Grep|Glob|Edit|MultiEdit|Write|NotebookEdit|Bash|mcp__support-agent__list_support_case_comments.
#
# G1: blocks any call that names a path under a `.brief/` directory until the harness stamp
#     for that evidence directory is valid (the brief itself is also sealed at rest).
# G2: blocks any call that names the hook key, the stamp or the arm records, and any write
#     to the audit log; brief_fetch.py runs only as `python -I .../brief_fetch.py <sub>`.
#     genie_record.py (T-1076) runs only as `python -I .../genie_record.py <sub>`; it seals the Genie
#     One record under `.brief/`, so G1 covers that record too.
# G4: denies the comment list to an armed Poirot author outside the poirot-brief-fetch agent.
# The rules live in brief-guard.py; this wrapper is the fast path. A crash fails closed.
# Personal: the share manifest omits it.
# SSOT: ~/etc/dotfiles/.claude/hooks/block-brief-order.sh ; deployed by claude-build.
set -uo pipefail

input=$(cat)
# Fast path: most tool calls never mention a brief or the comment tool. Case-insensitive,
# because APFS resolves `.BRIEF` to `.brief`.
shopt -s nocasematch
case "$input" in
  *brief*|*genie_record*|*list_support_case_comments*) ;;
  *) exit 0 ;;
esac

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
printf '%s' "$input" | /usr/bin/python3 -I "$here/brief-guard.py" pre
rc=$?
if [[ $rc -ne 0 && $rc -ne 2 ]]; then
  echo "Blocked: brief guard. The guard failed (exit $rc), so it cannot check the call." >&2
  exit 2
fi
exit "$rc"
