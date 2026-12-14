#!/usr/bin/env bash
# Block Bash commands that WRITE to sensitive paths.
# Called as a PreToolUse hook for the Bash tool, chained after the existing
# Bash guards (block-dangerous-rm.sh, validate-universe-git.sh).
#
# Why: block-sensitive-paths.sh protects ~/.ssh, ~/.aws, ~/.claude/settings.local.json,
# etc. — but only for the Write and Edit tools. A shell command (cp, mv, >, tee,
# sed -i, dd) can write those same paths untouched. This closes that bypass.
#
# Heuristic, not a parser. Each normalized sub-command is judged on its own: it
# is a write only if a redirect (> or >>) points AT a sensitive path, or it
# starts with a write verb (tee/cp/mv/install/ln/rsync/truncate/chmod/chown,
# sed -i, dd of=) and names a sensitive path. Read-only commands (cat, grep, ls,
# diff) that merely reference a sensitive path are allowed, including when they
# carry unrelated redirects such as `2>/dev/null` or `2>&1`. Errs toward
# blocking; if a legitimate command trips it, split the write out or unset the
# hook briefly.

input=$(cat)
cmd=$(jq -r '.tool_input.command // .command // ""' <<<"$input" 2>/dev/null)
hook_cwd=$(jq -r '.cwd // ""' <<<"$input" 2>/dev/null)

# Enrolled PII terms (spec P0d, D92). pii-hook.py allows when protection is off
# and blocks on every error once it is on. Personal: the shared copy omits it.
if [[ -f "$HOME/projects/coredump/private/pii.json" ]]; then
  _pii="$(dirname "${BASH_SOURCE[0]:-$0}")/pii-hook.py"
  if ! command -v python3 >/dev/null 2>&1 || [[ ! -f "$_pii" ]]; then
    echo "Blocked: PII term guard can't run (python3 or pii-hook.py missing); protection fails closed." >&2; exit 2
  fi
  if ! _why=$(printf '%s' "$input" | python3 -I "$_pii" bash); then
    echo "Blocked: ${_why:-PII term guard failed}" >&2; exit 2
  fi
fi
# Unwrap wrapped invocations (bash -c, env, docker/podman run, ...) so they cannot bypass the matcher; see lib-bash-normalize.sh.
# normalize_bash_cmd splits on ; & | and newlines, so $segments holds one sub-command per line.
# The second pass deletes quote characters instead of replacing them with spaces, so a path split by
# quoting (the home variable quoted, then a slash and the file name) rejoins and still matches.
_q=$'"\''; stripped="${cmd//[$_q]/}"
_nd="$(dirname "${BASH_SOURCE[0]:-$0}")"; segments="$cmd"$'\n'"$stripped"; [[ -f "$_nd/lib-bash-normalize.sh" ]] && { . "$_nd/lib-bash-normalize.sh"; segments="$(normalize_bash_cmd "$cmd")"$'\n'"$(normalize_bash_cmd "$stripped")"; }

# Keep this list in sync with block-sensitive-paths.sh (sensitive_patterns).
sensitive_patterns=(
  "$HOME/.ssh/"
  "$HOME/.aws/"
  "$HOME/.gnupg/"
  "$HOME/.claude/settings.local.json"
  "$HOME/.claude/policy-limits.json"
  "$HOME/.claude/plugins/"
  # ~/.claude/skills/ intentionally omitted; see block-sensitive-paths.sh.
  "$HOME/.bashrc"
  "$HOME/.bash_profile"
  "$HOME/.zshrc"
  "$HOME/.profile"
  "$HOME/.env"
  "$HOME/.netrc"
  "$HOME/.npmrc"
  "$HOME/.claude.json"
  "$HOME/.config/mcp/config.json"
  "$HOME/Downloads/ai/state/broker"
  # PII term store (spec P0d R5): only the owner changes it.
  "$HOME/projects/coredump/private/pii."
  "$HOME/projects/coredump/private/terms.hash"
  "$HOME/projects/coredump/private/allow.txt"
)

# Also match the unexpanded spellings of the home dir that commands use: the literal
# tilde, $HOME, and ${HOME}. The hook sees command text, so these never equal the expanded path.
lit_var='$HOME'; lit_brace='${HOME}'
extra=()
for p in "${sensitive_patterns[@]}"; do
  extra+=("${p/#$HOME/\~}" "${p/#$HOME/$lit_var}" "${p/#$HOME/$lit_brace}")
done
sensitive_patterns+=("${extra[@]}")

# Write verbs, as the FIRST token of a sub-command (optionally behind sudo), or
# after find -exec/-execdir. Anchoring at the start keeps `grep install ~/.npmrc`
# a read.
verb='(tee|cp|mv|install|ln|rsync|truncate|chmod|chown|rm|unlink)'
sudo_prefix='(sudo[[:space:]]+(-[^[:space:]]+[[:space:]]+)*)?'
verb_re="^${sudo_prefix}${verb}([[:space:]]|\$)|-exec(dir)?[[:space:]]+${verb}([[:space:]]|\$)"
sed_i_re='^(sudo[[:space:]]+)?(sed|perl|ruby)[[:space:]]+(.*[[:space:]])?(-[A-Za-z]*i[^[:space:]]*|--in-place[^[:space:]]*)([[:space:]]|$)'
awk_i_re='^(sudo[[:space:]]+)?g?awk[[:space:]]+(.*[[:space:]])?-i[[:space:]]*inplace'
dd_re='^(sudo[[:space:]]+)?dd[[:space:]]+(.*[[:space:]])?of='

while IFS= read -r seg; do
  [[ -z "$seg" ]] && continue
  for pattern in "${sensitive_patterns[@]}"; do
    [[ "$seg" == *"$pattern"* ]] || continue
    write=0
    # Redirect whose target is the sensitive path (quoted "$pattern" is literal in =~).
    [[ "$seg" =~ \>\>?[[:space:]]*"$pattern" ]] && write=1
    # Write verb as the command (or under find -exec) that names the path.
    [[ "$write" == 0 ]] && echo "$seg" | grep -Eq -- "$verb_re" && write=1
    [[ "$write" == 0 ]] && echo "$seg" | grep -Eq -- "$sed_i_re" && write=1
    [[ "$write" == 0 ]] && echo "$seg" | grep -Eq -- "$awk_i_re" && write=1
    [[ "$write" == 0 ]] && echo "$seg" | grep -Eq -- "$dd_re" && write=1
    if [[ "$write" == 1 ]]; then
      echo "Blocked: Bash command appears to write to sensitive path '$pattern'. The Write/Edit guard does not cover shell writes; this hook closes that gap. If this is a legitimate write, unset this hook entry temporarily, or perform it manually." >&2
      exit 2
    fi
  done
done <<< "$segments"

# .env writes in any Coredump checkout (main clone, worktrees, symlinked aliases),
# absolute or relative to the cwd or an earlier cd. lib-coredump.sh compares
# repository identity and blocks when the directory can't be classified (P0e).
if [[ -f "$_nd/lib-coredump.sh" ]]; then
  . "$_nd/lib-coredump.sh"
  if coredump_bash_env_write "$cmd" "${hook_cwd:-$PWD}"; then
    echo "Blocked: Bash command appears to write a .env file in a Coredump checkout (or a directory the hook can't classify). Tokens belong in the Cloudflare dashboard or keychain; edit .env files by hand." >&2
    exit 2
  fi
elif echo "$cmd" | grep -Eq 'projects/coredump[^[:space:]]*/\.env|(>|tee|cp|mv)[^;&|]*\.env' && [[ "$hook_cwd" == *"/projects/coredump"* ]]; then
  echo "Blocked: .env write near the Coredump repo, and the guard helper (lib-coredump.sh) is missing." >&2
  exit 2
fi

exit 0
