#!/usr/bin/env bash
# Block Write/Edit operations targeting sensitive paths.
# Called as a PreToolUse hook for Write and Edit tools.

file_path=$(jq -r '.tool_input.file_path // .file_path // ""' 2>/dev/null)

# Resolve ~ to $HOME for comparison
resolved="$file_path"

sensitive_patterns=(
  "$HOME/.ssh/"
  "$HOME/.aws/"
  "$HOME/.gnupg/"
  "$HOME/.claude/settings.local.json"
  "$HOME/.claude/policy-limits.json"
  "$HOME/.claude/plugins/"
  # ~/.claude/skills/ is intentionally NOT here: every skill there is the
  # user's own, and Claude deploys and edits them. Plugin skills stay
  # protected under ~/.claude/plugins/.
  "$HOME/.bashrc"
  "$HOME/.bash_profile"
  "$HOME/.zshrc"
  "$HOME/.profile"
  "$HOME/.env"
  "$HOME/.netrc"
  "$HOME/.npmrc"
  # MCP config: dual-surface files that auto-regenerate; hand-edits corrupt the live fleet.
  "$HOME/.claude.json"
  "$HOME/.config/mcp/config.json"
  # Pipe Piper broker daemon artifacts: written only by the broker, never by the skill.
  # Prefix-matches broker-health.json, broker.log, broker-ancestor/, broker-sentinel-mtime.
  # NOTE: state/locks/ is intentionally NOT here — the orchestrate skill writes locks inline on laptop.
  "$HOME/Downloads/ai/state/broker"
  # Coredump blog secrets: prefix also covers .env.local, .env.production.
  "$HOME/projects/coredump/.env"
)

for pattern in "${sensitive_patterns[@]}"; do
  if [[ "$resolved" == "$pattern" || "$resolved" == "$pattern"* ]]; then
    if [[ "$resolved" == "$HOME/.claude/skills/"* ]]; then
      echo "Blocked: Write/Edit to derived skill path '$file_path'. Edit the SSOT at ~/projects/ instead, then run claude-build to deploy." >&2
    else
      echo "Blocked: Write/Edit to sensitive path '$file_path' requires manual approval. Remove this hook entry temporarily if you need to modify this file." >&2
    fi
    exit 2
  fi
done

exit 0
