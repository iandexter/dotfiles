#!/usr/bin/env bash
# PreToolUse Write/Edit hook: block writing live secret MATERIAL into files.
# Scans the content being written (Write .content, Edit .new_string).
# Override: ALLOW_SECRET_WRITE=1 (read at session start).
#
# Deliberately NARROW. This user's IAM / token / SCIM / OIDC investigation docs
# routinely quote AKIA ids, JWTs, and token *prefixes* as evidence, so matching
# those would false-positive constantly. We match only material that is never
# legitimately written to a file: a private-key block, or a full-length live
# credential value in an assignment. Widen only with care.
#
# SSOT: ~/etc/dotfiles/.claude/hooks/block-secret-writes.sh ; deployed by claude-build.

set -uo pipefail
input=$(cat)
# Enrolled PII terms (spec P0d, D92). pii-hook.py allows when protection is off
# and blocks on every error once it is on. Personal: the shared copy omits it.
if [[ -f "$HOME/projects/coredump/private/pii.json" ]]; then
  _pii="$(dirname "${BASH_SOURCE[0]:-$0}")/pii-hook.py"
  if ! command -v python3 >/dev/null 2>&1 || [[ ! -f "$_pii" ]]; then
    echo "Blocked: PII term guard can't run (python3 or pii-hook.py missing); protection fails closed." >&2; exit 2
  fi
  if ! _why=$(printf '%s' "$input" | python3 -I "$_pii" write); then
    echo "Blocked: ${_why:-PII term guard failed}" >&2; exit 2
  fi
fi

content=$(jq -r '.tool_input.content // .tool_input.new_string // ""' <<<"$input" 2>/dev/null)
[[ -z "$content" ]] && exit 0
[[ "${ALLOW_SECRET_WRITE:-0}" == "1" ]] && exit 0

# Never-legitimate-in-a-file signatures (very low false-positive):
patterns=(
  'BEGIN ((RSA|EC|OPENSSH|DSA|PGP) )?PRIVATE KEY'              # private key block
  'aws_secret_access_key[[:space:]]*[=:][[:space:]]*["'"'"']?[A-Za-z0-9/+]{40}'  # real 40-char AWS secret value
  # Coredump blog hosting tokens (Cloudflare, GitHub, webmention.io): a full-length
  # value in an assignment only, so prefixes quoted in IAM docs still pass.
  '(CLOUDFLARE_API_(TOKEN|KEY)|CF_API_TOKEN|GITHUB_TOKEN|GH_TOKEN|WEBMENTION_IO_TOKEN)[[:space:]]*[=:][[:space:]]*["'"'"']?[A-Za-z0-9_-]{30,}'
  'gh[pousr]_[A-Za-z0-9]{36,}'      # full-length GitHub classic/OAuth/app token
  'github_pat_[A-Za-z0-9_]{60,}'    # full-length GitHub fine-grained token
)
for p in "${patterns[@]}"; do
  if echo "$content" | grep -Eq "$p"; then
    echo "Blocked: content appears to contain live secret material (matched /$p/). If this is a redacted sample or test fixture, re-run with ALLOW_SECRET_WRITE=1 set in the environment." >&2
    exit 2
  fi
done
exit 0
