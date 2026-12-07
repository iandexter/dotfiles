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
  "$HOME/projects/coredump/.env"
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
verb='(tee|cp|mv|install|ln|rsync|truncate|chmod|chown)'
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

# Relative .env writes inside the Coredump repo (`echo X > .env.local` with the
# repo as cwd) never contain the absolute path above, so check them by name.
if [[ "$hook_cwd" == "$HOME/projects/coredump" || "$hook_cwd" == "$HOME/projects/coredump/"* ]]; then
  env_re='(^|[[:space:]/])\.env[^[:space:]/]*([[:space:]]|$)'
  while IFS= read -r seg; do
    [[ -z "$seg" ]] && continue
    write=0
    echo "$seg" | grep -Eq -- '>>?[[:space:]]*(\./)?\.env' && write=1
    if [[ "$write" == 0 ]] && echo "$seg" | grep -Eq -- "$env_re"; then
      for re in "$verb_re" "$sed_i_re" "$awk_i_re" "$dd_re"; do
        echo "$seg" | grep -Eq -- "$re" && write=1
      done
    fi
    if [[ "$write" == 1 ]]; then
      echo "Blocked: Bash command appears to write a .env file in the Coredump repo. Tokens belong in the Cloudflare dashboard or keychain; Ian edits .env files by hand." >&2
      exit 2
    fi
  done <<< "$segments"
fi

exit 0
