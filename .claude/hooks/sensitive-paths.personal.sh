#!/usr/bin/env bash
# Personal Write/Edit checks, sourced by block-sensitive-paths.sh. Not shared to
# the work repo (the share manifest omits it).
# personal_path_blocked <absolute path>: return 0 and print a reason to block.
# SSOT: ~/etc/dotfiles/.claude/hooks/sensitive-paths.personal.sh ; deployed by claude-build.

personal_path_blocked() {
  local lib; lib="$(dirname "${BASH_SOURCE[0]}")/lib-coredump.sh"
  if [[ ! -f "$lib" ]]; then
    # Fail closed for the one case this file guards.
    [[ "${1##*/}" == .env* && "$1" == *"/projects/coredump"* ]] && { echo "Coredump .env file (guard helper missing)."; return 0; }
    return 1
  fi
  . "$lib"
  if coredump_env_write_blocked "$1"; then
    echo "a .env file in a Coredump checkout (or a directory the hook can't classify). Tokens belong in the Cloudflare dashboard or keychain; edit .env files by hand."
    return 0
  fi
  return 1
}
