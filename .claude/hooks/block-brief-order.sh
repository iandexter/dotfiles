#!/usr/bin/env bash
# PreToolUse Read|Grep|Bash hook for the Poirot brief-order rule (T-1056).
#
# A brief file (brief-<case>.md or brief.md) inside an evidence or investigations
# directory stays unread until findings-pre-brief.md in that directory has
# `written: <UTC>` on line 1. brief_fetch.py open enforces the same check. This hook
# closes the direct-read path, which the helper cannot see.
#
# Covered: Read file_path, Grep path, and Bash commands that name a brief path
# (any verb). Not covered: globs over a whole directory, names built from variables,
# symlinks, and copies made under a name this hook does not parse.
# Fails closed when the tool input cannot be parsed and mentions a brief.
# Personal: the share manifest omits it.
# SSOT: ~/etc/dotfiles/.claude/hooks/block-brief-order.sh ; deployed by claude-build.
set -uo pipefail

input=$(cat)
# Fast path: most tool calls never mention a brief.
case "$input" in *brief*) ;; *) exit 0 ;; esac

block() {
  echo "Blocked: brief-order rule. Write findings-pre-brief.md first, with \`written: <UTC>\` on line 1. Then open the brief with brief_fetch.py open." >&2
  exit 2
}

tool=$(jq -r '.tool_name // ""' <<<"$input" 2>/dev/null) || {
  echo "Blocked: brief-order rule. The hook cannot parse the tool input, so it cannot check the brief order." >&2
  exit 2
}
cwd=$(jq -r '.cwd // ""' <<<"$input" 2>/dev/null)

re_brief='^brief([-*?[][^/]*)?\.md$'
re_dir='(^|/)(evidence|investigations?)(/|$)'
re_written='^written: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z[[:space:]]*$'

# Block when PATH names a brief in an evidence or investigation directory whose
# findings file is not written. A relative path resolves against the session cwd.
check_path() {
  local p="$1" dir base first
  [[ "$p" == \~/* ]] && p="$HOME/${p#\~/}"
  [[ "$p" == /* ]] || p="$cwd/$p"
  dir="${p%/*}"
  base="${p##*/}"
  [[ "$base" =~ $re_brief ]] || return 0
  [[ "$dir" =~ $re_dir ]] || return 0
  # Head reads line 1 only; the regex then requires the full written: stamp on that line.
  first=$(head -n 1 "$dir/findings-pre-brief.md" 2>/dev/null)
  [[ "$first" =~ $re_written ]] && return 0
  block
}

case "$tool" in
  Read)
    check_path "$(jq -r '.tool_input.file_path // ""' <<<"$input")" ;;
  Grep)
    check_path "$(jq -r '.tool_input.path // ""' <<<"$input")" ;;
  Bash)
    cmd=$(jq -r '.tool_input.command // ""' <<<"$input")
    # Quotes are dropped first so brief-""01234567.md and 'brief-'+'x.md' still form one token.
    cmd=${cmd//[\'\"]/}
    # A path token is a run of non-separator characters that contains "brief".
    q="'"
    tok_class="[^][:space:]\"${q}\`;|&<>()=]"
    while IFS= read -r t; do
      [[ -n "$t" ]] && check_path "$t"
    done < <(grep -oE "${tok_class}*brief${tok_class}*" <<<"$cmd")
    ;;
esac
exit 0
