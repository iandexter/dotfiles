#!/usr/bin/env bash
# PreToolUse Read|Grep|Bash hook: no Claude session reads the Coredump privacy keys
# (spec P2a R3, D100). With the gate key, a session could sign a privacy receipt without
# running the check; with the term or fingerprint key, it could test guesses at terms.
# The tools that need the keys (pii_terms.py, check_pii.py, privacy_gate.py) read them
# themselves; their command lines never name a key, so they still run.
#
# Covered: Read and Grep inside any Coredump checkout's private/ folder; Bash commands
# that name a key file, or that read or copy from private/ with a content tool or a glob.
# Heuristic (shell built from variables or eval slips past), biased to block.
# Personal: the share manifest omits it.
# SSOT: ~/etc/dotfiles/.claude/hooks/block-key-reads.sh ; deployed by claude-build.
set -uo pipefail
input=$(cat)
tool=$(jq -r '.tool_name // ""' <<<"$input" 2>/dev/null)
block() { echo "Blocked: $1 The Coredump privacy keys stay unread; the tools read them themselves." >&2; exit 2; }

in_private() {  # $1 = path; true if it sits in private/ of the main clone or a worktree
  local p="$1"
  [[ "$p" == "~/"* ]] && p="$HOME/${p#\~/}"
  [[ "$p" == /* ]] || p="$(jq -r '.cwd // ""' <<<"$input")/$p"
  [[ "$p" == "$HOME/projects/coredump/private"* || "$p" == "$HOME/projects/coredump-worktrees/"*"/private"* ]]
}

case "$tool" in
  Read)
    f=$(jq -r '.tool_input.file_path // ""' <<<"$input")
    if in_private "$f" && [[ "$f" =~ \.key(\.(old|new|discarded))?$ ]]; then block "Read of a key file."; fi ;;
  Grep)
    p=$(jq -r '.tool_input.path // ""' <<<"$input")
    if [[ -n "$p" ]] && in_private "$p"; then block "Grep inside private/ would read the key files."; fi ;;
  Bash)
    c=$(jq -r '.tool_input.command // ""' <<<"$input")
    _q=$'"\''; c2="${c//[$_q]/}"
    if grep -Eq '(pii|gate|fingerprint)\.key|private/[^[:space:]]*\.key' <<<"$c2"; then
      block "The command names a key file."
    fi
    # Reading or copying from private/ with a content tool or a glob (cat private/*, grep -r . private/).
    if grep -Eq 'private(/|[[:space:]]|$)' <<<"$c2" && \
       grep -Eq '(^|[;&|[:space:]])(cat|head|tail|less|more|xxd|od|hexdump|base64|strings|cp|rsync|tar|zip|grep|rg|ag|awk|sed|python3?|perl|ruby|node)([[:space:]]|$)' <<<"$c2" && \
       grep -Eq 'private/\*|private/?([[:space:]]|$)|-r[a-zA-Z]*[[:space:]].*private' <<<"$c2"; then
      block "The command reads or copies the private/ folder as a whole."
    fi ;;
esac
exit 0
