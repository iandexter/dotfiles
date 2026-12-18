#!/usr/bin/env bash
# PostToolUse hook for the Poirot brief guard (T-1062). Matcher: Write|Edit|MultiEdit|Skill|Bash|Agent|Task|SubagentHandback.
#
# Runs in the harness after a tool call succeeds. Writes the unlock stamp (HMAC) when a Write or
# Edit of author-draft-pre-brief.md (or the legacy findings-pre-brief.md, T-1070) succeeds, logs brief_fetch.py and
# genie_record.py (T-1076) open calls, arms a Poirot author
# (Skill investigate-support or brief_fetch.py targets), and checks what the poirot-brief-fetch
# subagent returned: its Agent result, or its SubagentHandback when it ran in the background (T-1084).
# Never blocks: the tool already ran. The rules live in brief-guard.py.
# Personal: the share manifest omits it.
# SSOT: ~/etc/dotfiles/.claude/hooks/brief-guard-post.sh ; deployed by claude-build.
set -uo pipefail

input=$(cat)
case "$input" in
  *author-draft-pre-brief*|*findings-pre-brief*|*investigate-support*|*brief_fetch*|*genie_record*|*poirot-brief-fetch*) ;;
  *) exit 0 ;;
esac

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
printf '%s' "$input" | /usr/bin/python3 -I "$here/brief-guard.py" post
