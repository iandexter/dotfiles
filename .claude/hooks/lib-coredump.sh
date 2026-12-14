#!/usr/bin/env bash
# Shared helper: is a directory, or a git command's target, the Coredump blog repo?
#
# Coredump publishes on every push to main, so a push from ANY checkout of it
# (the main clone or any worktree, wherever it lives) is a publish. Path
# spellings can't tell: worktrees live outside the repo and symlinks alias it.
# So compare canonical repository identities: a worktree's --git-common-dir is
# the main clone's .git (spec P0a, D89).
#
# coredump_state <dir>        0 = Coredump, 1 = confirmed not, 2 = cannot tell
# coredump_push_blocked <raw command> <cwd>
#                             0 (true) when a push segment targets Coredump or an
#                             unknown repository; 1 otherwise.
#
# Heuristic, not a shell parser (same limits as lib-bash-normalize.sh, which it
# uses). Biased to over-block: a target it cannot resolve counts as Coredump.
#
# SSOT: ~/etc/dotfiles/.claude/hooks/lib-coredump.sh ; deployed by claude-build.
# Not wired as a hook in settings.json; sourced by the guard scripts.

_cd_lib_dir="$(dirname "${BASH_SOURCE[0]}")"
[[ -f "$_cd_lib_dir/lib-bash-normalize.sh" ]] && . "$_cd_lib_dir/lib-bash-normalize.sh"

_coredump_home_git() {
  # Prints the canonical .git of the main clone. Returns 1 when no Coredump clone
  # exists on this host (nothing to protect), 2 when one exists but can't resolve.
  [[ -e "$HOME/projects/coredump" ]] || return 1
  (cd "$HOME/projects/coredump/.git" 2>/dev/null && pwd -P) || return 2
}

coredump_state() {
  local d e home rc
  home=$(_coredump_home_git); rc=$?
  (( rc == 1 )) && return 1
  (( rc == 2 )) && return 2
  [[ -n "${1:-}" ]] || return 2
  d=$(cd "$1" 2>/dev/null && pwd -P) || return 2
  # Inherited GIT_* variables would make rev-parse answer for another repo.
  e=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
      git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>&1) \
    || { [[ "$e" == *"not a git repository"* ]] && return 1; return 2; }
  e=$(cd "$e" 2>/dev/null && pwd -P) || return 2
  [[ "$e" == "$home" ]] && return 0 || return 1
}

# State of a --git-dir / GIT_DIR value: the main .git itself, or a worktree's
# .git/worktrees/<name> whose `commondir` file points back at it.
_coredump_gitdir_state() {
  local g home rc c
  home=$(_coredump_home_git); rc=$?
  (( rc == 1 )) && return 1
  (( rc == 2 )) && return 2
  g=$(cd "$1" 2>/dev/null && pwd -P) || return 2
  [[ "$g" == "$home" ]] && return 0
  if [[ -f "$g/commondir" ]]; then
    c=$(cat "$g/commondir" 2>/dev/null) || return 2
    [[ "$c" == /* ]] || c="$g/$c"
    c=$(cd "$c" 2>/dev/null && pwd -P) || return 2
    [[ "$c" == "$home" ]] && return 0 || return 1
  fi
  [[ -f "$g/HEAD" ]] && return 1   # some other repository's git dir
  return 2
}

# Resolve path $2 against directory $1. Prints the path; returns 2 if unknown
# (a variable other than HOME, a command substitution, `cd -`, or base unknown).
_coredump_resolve() {
  local base="$1" p="$2"
  case "$p" in
    '~') p="$HOME" ;;
    '~/'*) p="$HOME/${p#\~/}" ;;
  esac
  p="${p//\$\{HOME\}/$HOME}"
  p="${p//\$HOME/$HOME}"
  [[ "$p" == *'$'* || "$p" == *'`'* || "$p" == '-' || -z "$p" ]] && return 2
  if [[ "$p" != /* ]]; then
    [[ -n "$base" && "$base" != "?" ]] || return 2
    p="$base/$p"
  fi
  printf '%s' "$p"
}

coredump_push_blocked() {
  local raw="$1" cur="${2:-$PWD}" seg tok i n sub dyn push st
  local -a dirs=("$cur") targets toks
  local -a gitdirs=()

  # GIT_DIR assignments anywhere in the command (VAR=val git push, export GIT_DIR=...).
  # The normalizer drops leading assignments, so read them from the raw text.
  while IFS= read -r tok; do
    [[ -n "$tok" ]] && gitdirs+=("$tok")
  done < <(printf '%s' "$raw" | tr -d "\"'" | grep -Eo '(^|[^A-Za-z0-9_])GIT_(DIR|COMMON_DIR|WORK_TREE)=[^[:space:];&|]+' | sed -E 's/^[^G]*GIT_[A-Z_]+=//')

  while IFS= read -r seg; do
    [[ -z "$seg" ]] && continue
    read -ra toks <<< "$seg"
    n=${#toks[@]}
    # cd changes the directory for every later segment.
    if [[ "${toks[0]}" == "cd" || "${toks[0]}" == "pushd" ]]; then
      if (( n == 1 )); then cur="$HOME"; else cur=$(_coredump_resolve "$cur" "${toks[1]}") || cur="?"; fi
      dirs+=("$cur")
      continue
    fi
    dyn=0; push=0; targets=()
    if [[ "${toks[0]}" == *'$'* || "${toks[0]}" == *'`'* ]]; then
      # "$g" push: an executable the hook can't see, followed by a push.
      for (( i = 1; i < n; i++ )); do [[ "${toks[$i]}" == push ]] && dyn=1; done
    elif [[ "${toks[0]}" == git || "${toks[0]}" == */git ]]; then
      local here="$cur"
      i=1
      while (( i < n )); do
        tok="${toks[$i]}"
        case "$tok" in
          -C) here=$(_coredump_resolve "$here" "${toks[$((i+1))]:-}") || here="?"; targets+=("$here"); i=$((i+2)) ;;
          -C*) here=$(_coredump_resolve "$here" "${tok#-C}") || here="?"; targets+=("$here"); i=$((i+1)) ;;
          --git-dir=*) gitdirs+=("$(_coredump_resolve "$here" "${tok#--git-dir=}" || echo '?')"); i=$((i+1)) ;;
          --git-dir) gitdirs+=("$(_coredump_resolve "$here" "${toks[$((i+1))]:-}" || echo '?')"); i=$((i+2)) ;;
          -c|--work-tree|--namespace|--exec-path|--super-prefix|--config-env) i=$((i+2)) ;;
          -*) i=$((i+1)) ;;
          *) break ;;
        esac
      done
      sub="${toks[$i]:-}"
      [[ "$sub" == push ]] && push=1
      [[ "$sub" == *'$'* || "$sub" == *'`'* ]] && dyn=1
    else
      continue
    fi
    (( push || dyn )) || continue
    for tok in "${dirs[@]}" ${targets[@]+"${targets[@]}"}; do
      [[ "$tok" == "?" ]] && return 0
      coredump_state "$tok"; st=$?
      (( st == 0 || st == 2 )) && return 0
    done
    for tok in ${gitdirs[@]+"${gitdirs[@]}"}; do
      [[ "$tok" == "?" ]] && return 0
      _coredump_gitdir_state "$tok"; st=$?
      (( st == 0 || st == 2 )) && return 0
    done
  done < <(normalize_bash_cmd "$raw")
  return 1
}

# --- .env guards (spec P0e) --------------------------------------------------

# coredump_env_write_blocked <absolute path>
# 0 (true) when the basename is .env* and the nearest existing ancestor is in a
# Coredump checkout or can't be classified. Symlinked parents are followed, so
# an alias or a new file under a symlink into a worktree still counts.
coredump_env_write_blocked() {
  local p="$1" base anc st
  base="${p##*/}"
  [[ "$base" == .env* ]] || return 1
  anc="${p%/*}"; [[ -z "$anc" ]] && anc="/"
  while [[ ! -d "$anc" && "$anc" != "/" && -n "$anc" ]]; do anc="${anc%/*}"; [[ -z "$anc" ]] && anc="/"; done
  coredump_state "$anc"; st=$?
  (( st == 0 || st == 2 ))
}

# coredump_bash_env_write <raw command> <cwd>
# 0 (true) when a sub-command writes a .env* file (redirect, tee, cp, mv,
# install, ln, rsync, truncate, dd of=, sed/perl -i) that coredump_env_write_blocked
# flags. Relative targets resolve against the cwd and any earlier cd.
coredump_bash_env_write() {
  local raw="$1" cur="${2:-$PWD}" seg tok t p n i
  local -a toks cands
  while IFS= read -r seg; do
    [[ -z "$seg" ]] && continue
    read -ra toks <<< "$seg"; n=${#toks[@]}
    if [[ "${toks[0]}" == cd || "${toks[0]}" == pushd ]]; then
      if (( n == 1 )); then cur="$HOME"; else cur=$(_coredump_resolve "$cur" "${toks[1]}") || cur="?"; fi
      continue
    fi
    cands=()
    # Redirect targets anywhere in the segment: >f, > f, x>>f, 2>f, &>f.
    while IFS= read -r t; do
      t="${t#*>}"; t="${t#>}"; t="${t#"${t%%[![:space:]]*}"}"
      [[ -n "$t" && "$t" != \&* ]] && cands+=("$t")
    done < <(printf '%s\n' "$seg" | grep -Eo '>>?[[:space:]]*[^[:space:]>&]+')
    # Write verbs: every argument is a candidate (over-blocks a .env read by cp).
    if [[ "${toks[0]}" =~ ^(tee|cp|mv|install|ln|rsync|truncate|sed|perl|dd)$ ]]; then
      for (( i = 1; i < n; i++ )); do
        tok="${toks[$i]#of=}"
        [[ "${toks[0]}" =~ ^(sed|perl)$ && ! "$seg" =~ (^|[[:space:]])-[A-Za-z]*i ]] && break
        [[ "$tok" == -* ]] || cands+=("$tok")
      done
    fi
    for t in ${cands[@]+"${cands[@]}"}; do
      [[ "${t##*/}" == .env* ]] || continue
      p=$(_coredump_resolve "$cur" "$t") || return 0
      coredump_env_write_blocked "$p" && return 0
    done
  done < <(normalize_bash_cmd "$raw")
  return 1
}
