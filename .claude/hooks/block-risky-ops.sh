#!/usr/bin/env bash
# PreToolUse Bash hook: gate supply-chain / deploy / publish operations behind
# an explicit per-op opt-in. These are deliberate acts, not casual side effects.
#
# Blocks (unless the matching ALLOW_* env var is set to 1 in the session env;
# like the other ALLOW_* hooks, the var is read at session start):
#   - package installs that run lifecycle scripts (npm/yarn/pnpm install|add|ci
#     without --ignore-scripts)                      -> ALLOW_NPM_SCRIPTS=1
#   - remote package execution (npx, pnpm dlx, yarn dlx)  -> ALLOW_NPX=1
#   - package publish (npm/yarn/pnpm publish)             -> ALLOW_PUBLISH=1
#   - deploys (wrangler/netlify/vercel/firebase/gh-pages,  -> ALLOW_DEPLOY=1
#     gcloud app deploy, aws deploy, aws s3 sync)
#   - git push --force / -f in any flag position             -> ALLOW_FORCE_PUSH=1
#     (--force-with-lease / --force-if-includes allowed)
#   - DNS / custom-domain writes (CF API POST/PUT/PATCH/DELETE, -> ALLOW_DNS=1
#     wrangler pages domain add|remove, flarectl dns, terraform/tofu apply|destroy)
#
# NOT covered here: plain git push (routine; protected-remote push is handled by
# validate-universe-git.sh); git --no-verify / -n (the org-managed
# ~/.config/llm-cli/hooks/guard_high_risk_commands.sh, wired in managed settings,
# already hard-blocks skipping git's own hooks).
#
# SSOT: ~/etc/dotfiles/.claude/hooks/block-risky-ops.sh ; deployed by claude-build.

set -uo pipefail
input=$(cat)
cmd=$(jq -r '.tool_input.command // .command // ""' <<<"$input" 2>/dev/null)
hook_cwd=$(jq -r '.cwd // ""' <<<"$input" 2>/dev/null)
[[ -z "$cmd" ]] && exit 0
raw_cmd="$cmd"
# Unwrap wrapped invocations (bash -c, env, command, docker/podman run, ...) so they can't bypass the matchers; see lib-bash-normalize.sh.
_nd="$(dirname "${BASH_SOURCE[0]:-$0}")"; norm=""; [[ -f "$_nd/lib-bash-normalize.sh" ]] && { . "$_nd/lib-bash-normalize.sh"; norm="$(normalize_bash_cmd "$cmd")"; cmd="$cmd"$'\n'"$norm"; }

block() { echo "Blocked: $1 Re-run with $2=1 set in the environment to allow." >&2; exit 2; }

# True if $1 is a `git [global-opts] <subcmd>` invocation. The subcommand is
# anchored (git, then any global options, then the subcommand), so a commit
# message / PR body that merely mentions the subcommand is NOT matched.
git_subcmd() {
  echo "$1" | grep -Eq "^([^[:space:]]*/)?git([[:space:]]+(-C[[:space:]]+[^[:space:]]+|-c[[:space:]]+[^[:space:]]+|--[A-Za-z][A-Za-z-]*(=[^[:space:]]*)?|-[A-Za-z]+))*[[:space:]]+$2([[:space:]]|\$)"
}

# 1. Package install that runs lifecycle scripts (arbitrary-code supply-chain surface).
if echo "$cmd" | grep -Eq '(^|[;&|])[[:space:]]*(npm[[:space:]]+(install|i|ci|add)|yarn[[:space:]]+(install|add)|pnpm[[:space:]]+(install|i|add))([[:space:]]|$)'; then
  if ! echo "$cmd" | grep -Eq -- '--ignore-scripts'; then
    [[ "${ALLOW_NPM_SCRIPTS:-0}" == "1" ]] || block "package install runs lifecycle scripts (supply-chain risk). Add --ignore-scripts, or allow." "ALLOW_NPM_SCRIPTS"
  fi
fi

# 2. Remote package execution.
if echo "$cmd" | grep -Eq '(^|[;&|])[[:space:]]*(npx|pnpm[[:space:]]+dlx|yarn[[:space:]]+dlx)([[:space:]]|$)'; then
  [[ "${ALLOW_NPX:-0}" == "1" ]] || block "npx/dlx executes remote package code without an install step." "ALLOW_NPX"
fi

# 3. Publish to a registry.
if echo "$cmd" | grep -Eq '(^|[;&|])[[:space:]]*(npm|yarn|pnpm)[[:space:]]+publish([[:space:]]|$)'; then
  [[ "${ALLOW_PUBLISH:-0}" == "1" ]] || block "package publish pushes to a public registry." "ALLOW_PUBLISH"
fi

# 4. Deploys / publish-to-host.
if echo "$cmd" | grep -Eq '(wrangler[[:space:]]+(pages[[:space:]]+)?(deploy|publish)|netlify[[:space:]]+deploy|vercel[[:space:]]+(deploy|--prod)|firebase[[:space:]]+deploy|(^|[[:space:]])gh-pages([[:space:]]|$)|gcloud[[:space:]]+app[[:space:]]+deploy|aws[[:space:]]+deploy|aws[[:space:]]+s3[[:space:]]+sync)'; then
  [[ "${ALLOW_DEPLOY:-0}" == "1" ]] || block "deploy / publish-to-host command." "ALLOW_DEPLOY"
fi

# 4b. DNS / custom-domain changes. A wrong record takes the site AND its MX
#     (email) offline, and TTL caching makes rollback slow. Read-only queries
#     (curl GET to the CF API, dig, wrangler pages domain list) stay allowed.
if echo "$cmd" | grep -Eq '(curl[^|;&]*(-X|--request)[[:space:]]*(POST|PUT|PATCH|DELETE)[^|;&]*api\.cloudflare\.com|curl[^|;&]*api\.cloudflare\.com[^|;&]*(-X|--request)[[:space:]]*(POST|PUT|PATCH|DELETE)|wrangler[[:space:]]+pages[[:space:]]+domain[[:space:]]+(add|remove|delete)|flarectl[[:space:]]+dns[[:space:]]+(create|update|delete|create-or-update)|terraform[[:space:]]+(apply|destroy)|tofu[[:space:]]+(apply|destroy))'; then
  [[ "${ALLOW_DNS:-0}" == "1" ]] || block "DNS / domain change (can take the site and its email offline)." "ALLOW_DNS"
fi

# 4c. Push-to-publish. The Coredump blog deploys on every push (Workers Builds),
#     so a push from ANY checkout of it (main clone or any worktree) is a
#     publish. lib-coredump.sh resolves every repository the command could
#     target (cwd, cd, -C, --git-dir, GIT_DIR) by canonical identity, and
#     counts a target it can't resolve as Coredump (spec P0a, D89).
if [[ -f "$_nd/lib-coredump.sh" ]]; then
  . "$_nd/lib-coredump.sh"
  if coredump_push_blocked "$raw_cmd" "${hook_cwd:-$PWD}"; then
    [[ "${ALLOW_PUBLISH_PUSH:-0}" == "1" ]] || block "git push targets the Coredump repo (or a repo the hook can't identify); a push publishes the site." "ALLOW_PUBLISH_PUSH"
  fi
elif echo "$raw_cmd" | grep -Eq '(^|[[:space:];&|])git([[:space:]].*)?[[:space:]]push([[:space:]]|$)'; then
  # Fail closed: without the helper the hook can't tell where a push goes.
  [[ "${ALLOW_PUBLISH_PUSH:-0}" == "1" ]] || block "git push guard helper (lib-coredump.sh) is missing." "ALLOW_PUBLISH_PUSH"
fi

# 4d. Host / CMS / repo-visibility writes that can publish or delete content.
#     `wrangler deploy` is section 4 (ALLOW_DEPLOY). `gh api` defaults to POST
#     when fields are passed, so -f/-F/--field/--raw-field/--input count as writes.
host_write_re='(gh[[:space:]]+repo[[:space:]]+(create|edit|delete|rename)([[:space:]]|$)'
host_write_re+='|gh[[:space:]]+api[^|;&]*[[:space:]](-X|--method)[[:space:]]*(POST|PUT|PATCH|DELETE)'
host_write_re+='|gh[[:space:]]+api[^|;&]*[[:space:]](-f|-F|--field|--raw-field|--input)([[:space:]=]|$)'
host_write_re+='|wrangler[[:space:]]+(versions[[:space:]]+(upload|deploy)|rollback|delete|secret[[:space:]]+(put|delete|bulk))([[:space:]]|$)'
host_write_re+='|wrangler[[:space:]]+(r2[[:space:]]+(object|bucket)|kv[[:space:]]+(key|namespace|bulk))[[:space:]]+(put|delete|create)([[:space:]]|$)'
host_write_re+='|curl[^|;&]*(-X|--request)[[:space:]]*(POST|PUT|PATCH|DELETE)[^|;&]*(googleapis\.com/blogger|webmention\.io)'
host_write_re+='|curl[^|;&]*(googleapis\.com/blogger|webmention\.io)[^|;&]*(-X|--request)[[:space:]]*(POST|PUT|PATCH|DELETE))'
if echo "$cmd" | grep -Eq "$host_write_re"; then
  [[ "${ALLOW_HOST_WRITE:-0}" == "1" ]] || block "host / CMS / repo-visibility write (can publish or delete content)." "ALLOW_HOST_WRITE"
fi

# 5. Force push (rewrites remote history). The deny rule Bash(git push --force *)
#    only catches the flag right after `push`; a flag at the end (git push origin
#    main --force) or a wrapped form (bash -c "git push -f") slips past it. This
#    closes both. --force-with-lease / --force-if-includes are the safe forms and
#    are allowed. Checked per normalized sub-command so a nearby `-f` on an
#    adjacent command (e.g. `git push && rm -f x`) can't false-trip.
#    `push` must be the git SUBCOMMAND (git [global-opts] push ...), so a commit
#    message or PR body that merely mentions "git push --force" is not blocked;
#    anchoring there removes the self-trip that forced `git commit -F <file>`.
while IFS= read -r _seg; do
  [[ "$_seg" == *git* && "$_seg" == *push* ]] || continue
  echo "$_seg" | grep -Eq -- '--force-with-lease|--force-if-includes' && continue
  if git_subcmd "$_seg" push && \
     echo "$_seg" | grep -Eq -- '(--force($|[[:space:]=])|(^|[[:space:]])-[A-Za-z]*f[A-Za-z]*([[:space:]]|$))'; then
    [[ "${ALLOW_FORCE_PUSH:-0}" == "1" ]] || block "git push --force rewrites remote history. Use --force-with-lease, or allow." "ALLOW_FORCE_PUSH"
  fi
done <<< "$norm"

exit 0
