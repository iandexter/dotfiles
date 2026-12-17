#!/usr/bin/env bash
# Tests for block-brief-order.sh (T-1056). Run: bash test-block-brief-order.sh
# Tests the hook beside this script unless HOOK names another copy.
# Cases run in phases: before findings, after findings, then a malformed findings file.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
HOOK="${HOOK:-$here/block-brief-order.sh}"
root=$(mktemp -d "${TMPDIR:-/tmp}/brief-order-test.XXXXXX")
case_dir="$root/Downloads/ai/investigations/01234567"
elsewhere="$root/elsewhere"
evidence_dir="$root/evidence"
mkdir -p "$case_dir" "$elsewhere" "$evidence_dir"
pass=0
fail=0

# check NAME WANT_EXIT JSON: run the hook on JSON and compare its exit code.
check() {
  local name="$1" want="$2" input="$3" got err
  err=$(printf '%s' "$input" | bash "$HOOK" 2>&1 >/dev/null)
  got=$?
  if [[ "$got" == "$want" ]]; then
    pass=$((pass + 1))
    echo "ok    exit=$got  $name"
  else
    fail=$((fail + 1))
    echo "FAIL  exit=$got want=$want  $name  stderr: $err"
  fi
}

read_in() { jq -cn --arg c "$1" --arg p "$2" '{tool_name:"Read", cwd:$c, tool_input:{file_path:$p}}'; }
grep_in() { jq -cn --arg c "$1" --arg p "$2" '{tool_name:"Grep", cwd:$c, tool_input:{pattern:"x", path:$p}}'; }
bash_in() { jq -cn --arg c "$1" --arg m "$2" '{tool_name:"Bash", cwd:$c, tool_input:{command:$m}}'; }

echo "== phase 1: no findings-pre-brief.md"
check "Read brief-<case>.md in investigations dir" 2 "$(read_in "$root" "$case_dir/brief-01234567.md")"
check "Read brief.md in investigations dir" 2 "$(read_in "$root" "$case_dir/brief.md")"
check "Read brief.md in evidence dir" 2 "$(read_in "$root" "$evidence_dir/brief.md")"
check "Read brief relative to session cwd" 2 "$(read_in "$case_dir" "brief-01234567.md")"
check "Grep path names a brief" 2 "$(grep_in "$root" "$case_dir/brief-01234567.md")"
check "Bash cat of an absolute brief path" 2 "$(bash_in "$root" "cat $case_dir/brief-01234567.md")"
check "Bash sed of a relative brief path" 2 "$(bash_in "$case_dir" "sed -n 1,5p brief.md")"
check "Bash python open of a quoted brief path" 2 "$(bash_in "$root" "python3 -c \"print(open('$case_dir/brief-01234567.md').read())\"")"
check "Bash glob over brief files" 2 "$(bash_in "$root" "cat $case_dir/brief-*.md")"
check "Bash name after an assignment" 2 "$(bash_in "$root" "F=$case_dir/brief.md; cat \$F")"
check "Bash name split by empty quotes" 2 "$(bash_in "$root" "cat $case_dir/brief-\"\"01234567.md")"
check "Python open with a name split by quotes and +" 2 "$(bash_in "$root" "python3 -c \"print(open('$case_dir/brief-'+'01234567.md').read())\"")"
check "Malformed brief-named path in evidence dir, stdin not JSON" 2 "not json brief"
check "brief_fetch.py open is allowed (the helper refuses)" 0 "$(bash_in "$root" "python3 -I ~/.claude/skills/investigate-support/scripts/brief_fetch.py open --case 01234567 --evidence-dir $case_dir")"
check "brief_fetch.py check is allowed" 0 "$(bash_in "$root" "python3 -I ~/.claude/skills/investigate-support/scripts/brief_fetch.py check --evidence-dir $case_dir")"
check "Read findings-pre-brief.md (not a brief)" 0 "$(read_in "$root" "$case_dir/findings-pre-brief.md")"
check "Read brief-plan.txt (not a brief)" 0 "$(read_in "$root" "$case_dir/brief-plan.txt")"
check "Read notes.md in investigations dir" 0 "$(read_in "$root" "$case_dir/notes.md")"
check "Read brief.md outside evidence or investigations" 0 "$(read_in "$root" "$elsewhere/brief.md")"
check "Bash cat of brief-<case>.md outside evidence or investigations" 0 "$(bash_in "$root" "cat $elsewhere/brief-01234567.md")"
check "Bash word brief in plain text" 0 "$(bash_in "$root" "echo 'brief summary' > $elsewhere/note.txt")"
check "Bash command with no brief mention" 0 "$(bash_in "$root" "ls $case_dir")"
check "Write tool is outside the matcher" 0 "$(jq -cn --arg p "$case_dir/brief-01234567.md" '{tool_name:"Write", cwd:"/", tool_input:{file_path:$p, content:"x"}}')"

printf 'written: 2026-12-17T10:00:00Z\n- finding one\n' > "$case_dir/findings-pre-brief.md"
echo "== phase 2: findings-pre-brief.md with written: on line 1"
check "Read brief-<case>.md after findings" 0 "$(read_in "$root" "$case_dir/brief-01234567.md")"
check "Bash cat of brief-<case>.md after findings" 0 "$(bash_in "$root" "cat $case_dir/brief-01234567.md")"
check "Grep path names a brief after findings" 0 "$(grep_in "$root" "$case_dir/brief.md")"

printf -- '- finding one\nwritten: 2026-12-17T10:00:00Z\n' > "$case_dir/findings-pre-brief.md"
echo "== phase 3: written: on line 2, not line 1"
check "Read brief-<case>.md when written: is not on line 1" 2 "$(read_in "$root" "$case_dir/brief-01234567.md")"

printf 'written: 17 Dec 2026\n' > "$case_dir/findings-pre-brief.md"
echo "== phase 4: written: without a UTC stamp"
check "Read brief-<case>.md with a non-UTC written: line" 2 "$(read_in "$root" "$case_dir/brief-01234567.md")"

echo
echo "$pass passed, $fail failed"
command rm -r "$root"
exit $(( fail > 0 ))
