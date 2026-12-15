#!/usr/bin/env bash
# PreToolUse guard for Write, Edit and Bash: block enrolled PII terms in personal contexts.
# Registered in the laptop settings only; arca-sync drops it for Arca.
# Inert until ~/projects/coredump/private/pii.json exists. Scope rules (work_roots) live in pii-hook.py.
# Disable: remove the entry in the Dropbox settings SSOT, or set "enabled": false in the config.
#
# SSOT: ~/etc/dotfiles/.claude/hooks/personal-pii-guard.sh ; deployed by claude-build.
# Personal: the share manifest omits it.

set -uo pipefail
input=$(cat)
[[ -f "$HOME/projects/coredump/private/pii.json" ]] || exit 0

_pii="$(dirname "${BASH_SOURCE[0]:-$0}")/pii-hook.py"
if ! command -v python3 >/dev/null 2>&1 || [[ ! -f "$_pii" ]]; then
  echo "Blocked: PII term guard can't run (python3 or pii-hook.py missing); protection fails closed." >&2; exit 2
fi

mode=write
jq -e '.tool_input | has("command")' <<<"$input" >/dev/null 2>&1 && mode=bash
if ! _why=$(printf '%s' "$input" | python3 -I "$_pii" "$mode"); then
  echo "Blocked: ${_why:-PII term guard failed}" >&2; exit 2
fi
exit 0
