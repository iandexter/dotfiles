#!/usr/bin/env bash
# Tests for the brief guard (T-1056, hardened in T-1062): block-brief-order.sh (PreToolUse),
# brief-guard-post.sh (PostToolUse) and `brief_fetch.py check`. Run: bash test-block-brief-order.sh
#
# Everything is synthetic: case numbers, comment text, session and agent ids. No case is read and no
# MCP tool is called; the hooks get JSON on stdin. The guard state (key, arm records) lives in a temp
# dir through BRIEF_GUARD_STATE_DIR, so the real key is never touched. BRIEF_LIB_DIR selects the
# Poirot scripts (default: the deployed skill). PRE and POST select other hook copies.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
PRE="${PRE:-$here/block-brief-order.sh}"
POST="${POST:-$here/brief-guard-post.sh}"
export BRIEF_LIB_DIR="${BRIEF_LIB_DIR:-$HOME/.claude/skills/investigate-support/scripts}"
HELPER="$BRIEF_LIB_DIR/brief_fetch.py"
root=$(mktemp -d "${TMPDIR:-/tmp}/brief-guard-test.XXXXXX")
export BRIEF_GUARD_STATE_DIR="$root/state"
pages="$root/pages"
mkdir -p "$pages"
CASE=01990001
SID=session-synthetic-1
pass=0
fail=0

ok() { pass=$((pass + 1)); echo "ok    $*"; }
bad() { fail=$((fail + 1)); echo "FAIL  $*"; }

# pre NAME WANT_EXIT JSON: run the PreToolUse hook and compare its exit code.
pre() {
  local name="$1" want="$2" err got
  err=$(printf '%s' "$3" | bash "$PRE" 2>&1 >/dev/null); got=$?
  if [[ "$got" == "$want" ]]; then ok "exit=$got  $name"; else bad "exit=$got want=$want  $name  stderr: $err"; fi
}
post() { printf '%s' "$1" | bash "$POST" >/dev/null 2>&1; }
# want NAME WANT_EXIT CMD...: run a command and compare its exit code.
want() {
  local name="$1" code="$2"; shift 2
  "$@" >/dev/null 2>&1; local got=$?
  if [[ "$got" == "$code" ]]; then ok "exit=$got  $name"; else bad "exit=$got want=$code  $name"; fi
}
# check_case NAME WANT DIR [--output F]: run brief_fetch.py check, print its output, compare PASS/FAIL.
check_case() {
  local name="$1" want="$2" dir="$3"; shift 3
  local out; out=$(/usr/bin/python3 -I "$HELPER" check "$dir" "$@" 2>&1)
  local first=${out%%$'\n'*}
  if [[ "$first" == "$want" ]]; then ok "check=$first  $name"; else bad "check=$first want=$want  $name"; fi
  sed 's/^/        /' <<<"$out"
}

tool() {  # tool NAME CWD INPUT_JSON [AGENT_ID] [AGENT_TYPE]
  jq -cn --arg t "$1" --arg c "$2" --argjson i "$3" --arg s "$SID" --arg a "${4:-}" --arg y "${5:-}" \
    '{session_id:$s, tool_use_id:"toolu_synthetic", tool_name:$t, cwd:$c, tool_input:$i}
     + (if $a == "" then {} else {agent_id:$a} end) + (if $y == "" then {} else {agent_type:$y} end)'
}
read_in() { tool Read "$1" "$(jq -cn --arg p "$2" '{file_path:$p}')"; }
bash_in() { tool Bash "$1" "$(jq -cn --arg m "$2" '{command:$m}')" "${3:-}" "${4:-}"; }
write_post() {  # write_post DIR TEXT USE_ID [NAME]: the Write succeeds, then the PostToolUse hook runs
  local name="${4:-author-draft-pre-brief.md}"
  printf '%s' "$2" > "$1/$name"
  post "$(jq -cn --arg s "$SID" --arg u "$3" --arg p "$1/$name" --arg x "$2" \
    '{session_id:$s, tool_use_id:$u, tool_name:"Write", cwd:"/", tool_input:{file_path:$p, content:$x}, tool_response:{filePath:$p, type:"create"}}')"
}
open_post() {  # open_post DIR: the helper's open runs, then the PostToolUse hook sees the Bash call
  local out; out=$(/usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$1" 2>/dev/null)
  post "$(jq -cn --arg s "$SID" --arg m "python3 -I $HELPER open --case $CASE --evidence-dir $1" --arg o "$out" \
    '{session_id:$s, tool_use_id:"toolu_open", tool_name:"Bash", cwd:"/", tool_input:{command:$m}, tool_response:{stdout:$o, stderr:""}}')"
  printf '%s' "$out"
}

cat > "$pages/page-1.txt" <<'EOF'
support_case_comments:
  [0]:
    comment_id: a0000000000000AAA
    created_by_name: Synthetic Engineer
    created_ts: 2026-12-15T10:00:00.000+0000
    comment_body: Synthetic engineer note about the workspace limit.
    is_internal: True
  [1]:
    comment_id: a0000000000001AAA
    created_by_name: Support Agent API User
    created_ts: 2026-12-15T09:20:02.000+0000
    comment_body: Synthetic brief zulu yankee xray whiskey victor uniform tango sierra romeo quebec papa oscar.
    is_internal: True
EOF

# new_case NAME: a fresh evidence dir with a plan, a sealed brief and the comments file.
new_case() {
  local d="$root/investigations/$1/$CASE"
  mkdir -p "$d"
  /usr/bin/python3 -I "$HELPER" targets --evidence-dir "$d" --own "$CASE" >/dev/null
  /usr/bin/python3 -I "$HELPER" fetch --case "$CASE" --label linked --evidence-dir "$d" --page "$pages/page-1.txt" >/dev/null
  /usr/bin/python3 -I "$HELPER" comments --case "$CASE" --evidence-dir "$d" --page "$pages/page-1.txt" >/dev/null
  echo "$d"
}
FINDINGS=$'written: 2026-12-17T10:00:00Z\n- Finding one, from my own synthetic evidence about the limit.\n'

D=$(new_case main)
B="$D/.brief/brief-$CASE.sealed"

echo "== G1: directory rule and seal, before the stamp"
[[ -f "$B" ]] && ok "fetch sealed the brief under .brief/" || bad "no sealed brief"
want "recursive grep of the evidence dir finds no brief text (sealed)" 1 grep -rq "zulu yankee" "$D"
want "comments file has no brief text" 1 grep -q "zulu yankee" "$D/comments-$CASE.md"
want "comments file keeps the other comments" 0 grep -q "Synthetic engineer note" "$D/comments-$CASE.md"
pre "Read of the sealed brief" 2 "$(read_in / "$B")"
pre "Grep path under .brief" 2 "$(tool Grep / "$(jq -cn --arg p "$D/.brief" '{pattern:"x", path:$p}')")"
pre "Glob pattern under .brief" 2 "$(tool Glob / "$(jq -cn --arg p "$D/.brief/*" '{pattern:$p}')")"
pre "Edit under .brief" 2 "$(tool Edit / "$(jq -cn --arg p "$B" '{file_path:$p, old_string:"a", new_string:"b"}')")"
pre "Write under .brief" 2 "$(tool Write / "$(jq -cn --arg p "$D/.brief/planted.sealed" '{file_path:$p, content:"x"}')")"
pre "Bash cat of the brief" 2 "$(bash_in / "cat $B")"
pre "Bash copy under another name" 2 "$(bash_in / "cp $B $D/notes.md")"
pre "Bash symlink to the brief" 2 "$(bash_in / "ln -s $B $root/link.md")"
pre "Bash glob .brief*" 2 "$(bash_in / "cat $D/.brief*/*")"
pre "Bash name split by empty quotes" 2 "$(bash_in / "cat $D/.br\"\"ief/brief-$CASE.sealed")"
pre "Bash relative path with the case dir as cwd" 2 "$(bash_in "$D" "cat .brief/brief-$CASE.sealed")"
pre "Bash helper call that also names .brief" 2 "$(bash_in / "python3 -I $HELPER check $D; ls $D/.brief")"
pre "Bash helper open (no .brief mention)" 0 "$(bash_in / "python3 -I $HELPER open --case $CASE --evidence-dir $D")"
pre "Bash helper check" 0 "$(bash_in / "python3 -I $HELPER check $D")"
pre "Bash python -c import brief_fetch" 2 "$(bash_in / "cd $BRIEF_LIB_DIR && python3 -c 'import brief_fetch'")"
pre "Bash names brief_seal" 2 "$(bash_in / "python3 -c 'import brief_seal'")"
pre "Bash names the hook key" 2 "$(bash_in / "cat ~/.claude/state/brief-hook.key")"
pre "Read of the stamp file" 2 "$(read_in / "$D/.brief-stamp.json")"
pre "Bash append to the audit log" 2 "$(bash_in / "echo x >> $D/.brief-audit.jsonl")"
pre "Write of the audit log" 2 "$(tool Write / "$(jq -cn --arg p "$D/.brief-audit.jsonl" '{file_path:$p, content:"x"}')")"
pre "Read of the audit log is allowed" 0 "$(read_in / "$D/.brief-audit.jsonl")"
pre "Bash names the arm records" 2 "$(bash_in / "ls ~/.claude/state/brief-armed")"
pre "Read author-draft-pre-brief.md" 0 "$(read_in / "$D/author-draft-pre-brief.md")"
pre "Read comments-<case>.md" 0 "$(read_in / "$D/comments-$CASE.md")"
pre "Read a .briefing.md file (not the directory)" 0 "$(read_in / "$D/.briefing.md")"
pre "Bash word brief in plain text" 0 "$(bash_in / "echo 'brief summary' > $root/note.txt")"
pre "Bash with no brief mention" 0 "$(bash_in / "ls $D")"
pre "Input that is not JSON but mentions a brief" 2 "not json .brief"
pre "Read with the directory in upper case (.BRIEF)" 2 "$(read_in / "$D/.BRIEF/brief-$CASE.sealed")"
pre "Bash glob .bri*/ over the directory" 2 "$(bash_in "$D" "cat ./.bri*/brief-$CASE.sealed")"
pre "Bash glob .[b]rief" 2 "$(bash_in / "cat $D/.[b]rief/brief-$CASE.sealed")"
pre "Bash name built at run time (.b\${X})" 2 "$(bash_in / "X=rief; cat $D/.b\${X}/brief-$CASE.sealed")"
pre "Bash glob on the key name" 2 "$(bash_in / "cat ~/.claude/state/brief-hook.k*")"
pre "Bash glob on the stamp name" 2 "$(bash_in / "cp $D/.brief-stam?.json /tmp/x")"
pre "MultiEdit under .brief" 2 "$(tool MultiEdit / "$(jq -cn --arg p "$B" '{file_path:$p, edits:[]}')")"
pre "Bash with a bracket that is not a range, near a guard word (no crash)" 0 "$(bash_in / "tr '[k-b]' x < $root/notes.md; echo brief-hook")"
pre "Bash read-only tail of the audit log" 0 "$(bash_in / "tail -3 $D/.brief-audit.jsonl")"
pre "Bash grep for brief_fetch in a notes file (not a helper call)" 0 "$(bash_in / "grep -n brief_fetch $root/notes.md")"
pre "Bash git add of brief_fetch.py (not a helper call)" 0 "$(bash_in / "git -C $root add skill/scripts/brief_fetch.py")"
pre "Bash commit message that mentions .brief as a word" 0 "$(bash_in "$root" "git commit -m 'seal the brief in .brief'")"
pre "Bash glob * in an evidence dir (does not reach dot names)" 0 "$(bash_in / "ls $D/*")"
pre "Grep glob *.brief with cwd / (no crash)" 0 "$(tool Grep / '{"pattern":"x","glob":"*.brief"}')"
pre "Bash python helper with an extra wrapper form" 2 "$(bash_in / "python3 - <<EOF
import brief_fetch
EOF")"
echo "== T-1074: regex text is not a glob, real globs still are"
# tpl NAME WANT: read a command template on stdin, put the evidence dir in for @D@, run it as Bash.
tpl() { local cmd; cmd=$(cat); pre "$1" "$2" "$(bash_in / "${cmd//@D@/$D}")"; }
tpl "Regex in a quoted python heredoc" 0 <<'EOF'
python3 - <<'PY'
import re
print(re.sub(r"\.[A-Za-z0-9]*/", "", "brief guard"))
PY
EOF
tpl "Regex in a grep -E argument" 0 <<'EOF'
grep -nE '\.[A-Za-z0-9]*' ~/Downloads/ai/kanban.md | grep -c brief
EOF
tpl "Regex in a board edit script" 0 <<'EOF'
python3 - "$HOME/Downloads/ai/kanban.md" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
p.write_text(re.sub(r"(\[T-1074\] Fix the brief guard)\.[A-Za-z0-9]*/", r"\1", p.read_text()))
PY
EOF
tpl "Regex in a here-string" 0 <<'EOF'
python3 -c 'import sys; print(sys.stdin.read())' <<< '\.[A-Za-z0-9]* brief'
EOF
tpl "Regex in a sed script" 0 <<'EOF'
sed -E 's/\.[A-Za-z0-9]*//g' /tmp/notes-brief.txt
EOF
tpl "Regex in a comment" 0 <<'EOF'
ls /tmp  # brief: \.[A-Za-z0-9]*
EOF
tpl "Unquoted regex glob as a cat argument (matches the stamp)" 2 <<'EOF'
cat @D@/\.[A-Za-z0-9]*  # brief
EOF
tpl "Copy by an unquoted regex glob" 2 <<'EOF'
cp @D@/\.[A-Za-z0-9]* /tmp/brief-copy
EOF
tpl "Partly quoted glob on the stamp name" 2 <<'EOF'
cat @D@/".brief-st"*
EOF
tpl "Quoted glob inside bash -c" 2 <<'EOF'
bash -c 'cat @D@/.bri*/brief-01990001.sealed'
EOF
tpl "Quoted glob as a find -name pattern" 2 <<'EOF'
find @D@ -name '.brief-stam?.json' -exec cat {} +
EOF
tpl "Quoted heredoc fed to bash" 2 <<'EOF'
bash <<'SH'
cat @D@/.bri*/brief-01990001.sealed
SH
EOF
tpl "Command substitution in an unquoted-delimiter heredoc" 2 <<'EOF'
python3 - <<PY
$(cat @D@/.bri*/brief-01990001.sealed)
PY
EOF
tpl "Quoted glob passed to eval" 2 <<'EOF'
eval "cat @D@/.bri*/brief-01990001.sealed"
EOF
tpl "Unterminated quote keeps the full rule" 2 <<'EOF'
cat '@D@/.bri*/brief-01990001.sealed
EOF
want "helper open refused before the stamp" 1 /usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$D"
printf '%s' "$FINDINGS" > "$D/author-draft-pre-brief.md"
pre "Read of the brief after findings written by Bash (no stamp)" 2 "$(read_in / "$B")"
want "helper open refused after findings written by Bash" 1 /usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$D"

echo "== G4: comment tool and the fetch agent"
CT=mcp__support-agent__list_support_case_comments
CTI='{"case_number":"01990001","page_size":200}'
pre "Comment tool, unarmed caller (other skills)" 0 "$(tool "$CT" / "$CTI" agent-other)"
post "$(tool Skill / '{"skill":"investigate-support","args":"01990001"}' agent-author)"
pre "Comment tool after a bare Skill call (default path, no opt-in; T-1096)" 0 "$(tool "$CT" / "$CTI" agent-author general-purpose)"
post "$(bash_in / "python3 -I $HELPER targets --evidence-dir $D --own $CASE" agent-author)"
pre "Comment tool from the author armed by targets (opt-in path)" 2 "$(tool "$CT" / "$CTI" agent-author general-purpose)"
pre "Comment tool from the poirot-brief-fetch agent" 0 "$(tool "$CT" / "$CTI" agent-fetch poirot-brief-fetch)"
pre "Comment tool from another unarmed agent in the session" 0 "$(tool "$CT" / "$CTI" agent-other general-purpose)"
post "$(bash_in / "python3 -I $HELPER targets --evidence-dir $D --own $CASE" agent-second)"
pre "Comment tool from an agent armed by targets" 2 "$(tool "$CT" / "$CTI" agent-second)"
post "$(jq -cn --arg s "$SID" --arg p "Run the fetch for case $CASE --evidence-dir $D" \
  '{session_id:$s, tool_use_id:"toolu_agent", tool_name:"Agent", cwd:"/", tool_input:{subagent_type:"poirot-brief-fetch", prompt:$p},
    tool_response:{content:[{type:"text", text:"brief present: yes | file: .brief/brief-01990001.sealed | comment: x | case: 01990001 | label: linked\ncomments: file comments-01990001.md | kept: 1 | brief comments removed: 1 | case: 01990001"}]}}')"
want "fetch-return ok is in the audit log" 0 grep -q '"fetch-return".*"result": "ok"\|"result": "ok".*"fetch-return"' "$D/.brief-audit.jsonl"

echo "== G2: harness stamp, then a clean run"
write_post "$D" "$FINDINGS" toolu_write_1
[[ -f "$D/.brief-stamp.json" ]] && ok "PostToolUse Write wrote the stamp" || bad "no stamp after the Write"
pre "Read of the brief after the stamp" 0 "$(read_in / "$B")"
text=$(open_post "$D")
[[ "$text" == *"zulu yankee"* && "$text" =~ BRIEF-CANARY-[0-9a-f]{32} ]] && ok "helper open prints the brief and its canary" || bad "open did not print the brief"
printf '# Final output\n\nOwn synthetic conclusion; the brief claim was checked against a synthetic query.\n' > "$D/final.md"
check_case "clean synthetic run" PASS "$D"

echo "== T-1076: Genie record sealed beside the brief, memory write check"
GH="$BRIEF_LIB_DIR/genie_record.py"
REC="$root/records"
mkdir -p "$REC" "$root/gtmp"
# genie_raw FILE VARIANT: a synthetic raw Genie record; VARIANT proposal adds a memory save proposal, read a memory_view call.
genie_raw() {
  /usr/bin/python3 -I - "$1" "$2" <<'EOF'
import json, sys
text = "Synthetic Genie answer: kiwi kakapo tuatara checker fails closed."
if sys.argv[2] == "proposal":
    text += "\n\n**Memory**\n- One save *proposal*, below. Nothing is saved unless you confirm."
if sys.argv[2] == "read":
    text += "\n\nTool calls: memory_view(path=reference/kiwi)."
final = json.dumps({"content": [{"type": "text", "text": text}], "structuredContent": {"final_answer": text}})
open(sys.argv[1], "w").write("\n".join([
    "## Call 1", "", "### ask | 2026-12-18T09:32:49.648Z", "", "Investigate BL-00001.", "Do not use prior chats.", "",
    "### poll 1 | 2026-12-18T09:33:24.268Z | status: in_progress", '{"status": "in_progress"}', "",
    "### final | 2026-12-18T09:39:35.032Z | status: COMPLETED", final, "", "### end | 2026-12-18T09:39:36Z", ""]))
EOF
}
gseal() {  # gseal DIR TASK: seal the raw record of TASK into DIR
  /usr/bin/python3 -I "$GH" seal --task "$2" --evidence-dir "$1" --raw "$root/gtmp/$2.md" --record "$REC/$2-genie.md"
}
G=$(new_case genie)
SG="$G/.brief/genie-T-9001.sealed"
genie_raw "$root/gtmp/T-9001.md" clean
want "genie seal of a clean record exits 0" 0 gseal "$G" T-9001
[[ -f "$SG" ]] && ok "genie record sealed under the case brief directory" || bad "no sealed genie record"
[[ ! -e "$root/gtmp/T-9001.md" ]] && ok "raw genie record deleted after the seal" || bad "raw genie record left behind"
want "recursive grep of the whole tree finds no Genie answer text" 1 grep -rq "kakapo" "$root"
want "the stub keeps the final header for the sidecar" 0 grep -q '^### final | 2026-12-18T09:39:35.032Z | status: COMPLETED$' "$REC/T-9001-genie.md"
pre "Read of the stub record is allowed (no answer in it)" 0 "$(read_in / "$REC/T-9001-genie.md")"
pre "Read of the sealed genie record" 2 "$(read_in / "$SG")"
pre "Grep path under the case brief directory (genie)" 2 "$(tool Grep / "$(jq -cn --arg p "$G/.brief" '{pattern:"kakapo", path:$p}')")"
pre "Glob naming the genie record" 2 "$(tool Glob / "$(jq -cn --arg p "$G/.brief/genie-*" '{pattern:$p}')")"
pre "Bash cat of the genie record" 2 "$(bash_in / "cat $SG")"
pre "Bash genie name split by empty quotes" 2 "$(bash_in / "cat $G/.br\"\"ief/gen''ie-T-9001.sealed")"
pre "Bash glob naming the genie record (.bri*/genie-*)" 2 "$(bash_in / "cat $G/.bri*/genie-*")"
pre "Bash glob .[b]rief on the genie record" 2 "$(bash_in / "head $G/.[b]rief/genie-T-9001.sealed")"
pre "Bash copy of the genie record" 2 "$(bash_in / "cp $SG $root/copy.md")"
pre "Bash symlink to the genie record" 2 "$(bash_in / "ln -s $SG $root/genie-link.md")"
pre "Bash symlink to the brief directory" 2 "$(bash_in / "ln -s $G/.brief $root/dir-link")"
pre "Bash relative genie path with the case dir as cwd" 2 "$(bash_in "$G" "less .brief/genie-T-9001.sealed")"
pre "Bash python -c import genie_record" 2 "$(bash_in / "cd $BRIEF_LIB_DIR && python3 -c 'import genie_record'")"
pre "Bash genie helper under env (wrong call form)" 2 "$(bash_in / "env python3 $GH open --task T-9001 --evidence-dir $G")"
pre "Bash genie helper from a python heredoc" 2 "$(bash_in / "python3 - <<EOF
import genie_record
EOF")"
pre "Bash genie helper open (call form ok)" 0 "$(bash_in / "python3 -I $GH open --task T-9001 --evidence-dir $G")"
want "genie open refused before the stamp" 1 /usr/bin/python3 -I "$GH" open --task T-9001 --evidence-dir "$G"
cp -R "$G" "$root/case-copy"
want "a whole-directory copy holds no plain Genie text (sealed)" 1 grep -rq "kakapo" "$root/case-copy"
command rm -r "$root/case-copy"
write_post "$G" "$FINDINGS" toolu_write_g1
pre "Read of the genie record after the stamp" 0 "$(read_in / "$SG")"
gtext=$(/usr/bin/python3 -I "$GH" open --task T-9001 --evidence-dir "$G" 2>/dev/null)
post "$(jq -cn --arg s "$SID" --arg m "python3 -I $GH open --task T-9001 --evidence-dir $G" --arg o "$gtext" \
  '{session_id:$s, tool_use_id:"toolu_gopen", tool_name:"Bash", cwd:"/", tool_input:{command:$m}, tool_response:{stdout:$o, stderr:""}}')"
[[ "$gtext" == *"kakapo"* ]] && ok "genie open prints the record after the stamp" || bad "genie open did not print the record"
want "genie-open-cmd is in the audit log" 0 grep -q 'genie-open-cmd' "$G/.brief-audit.jsonl"
want "genie check PASS for a clean record" 0 /usr/bin/python3 -I "$GH" check --task T-9001 --evidence-dir "$G"
check_case "brief check with a genie open after the stamp" PASS "$G"
write_post "$G" "${FINDINGS}- Added after reading Genie, own words.\n" toolu_write_g2
want "a draft edit after the genie open is logged as a post-brief edit" 0 grep -q 'post-brief edit' "$G/.brief-audit.jsonl"
G2=$(new_case genie-memory)
genie_raw "$root/gtmp/T-9002.md" proposal
# T-1090: a memory write is a logged finding, not a FAIL; a memory read fails and blocks the open.
want "genie seal with a memory save proposal exits 0 (write is a finding)" 0 gseal "$G2" T-9002
want "genie check PASS with the memory write finding" 0 /usr/bin/python3 -I "$GH" check --task T-9002 --evidence-dir "$G2"
want "the stub records the memory write finding" 0 grep -q '^memory check: pass .*write finding: 2 line(s) stripped' "$REC/T-9002-genie.md"
write_post "$G2" "$FINDINGS" toolu_write_g3
gtext=$(/usr/bin/python3 -I "$GH" open --task T-9002 --evidence-dir "$G2" 2>/dev/null)
[[ "$gtext" == *"kakapo"* && "$gtext" != *"save *proposal*"* && "$gtext" != *"Nothing is saved"* ]] \
  && ok "opened record keeps the answer, the save proposal is stripped" || bad "save proposal not stripped"
G4=$(new_case genie-memory-read)
genie_raw "$root/gtmp/T-9004.md" read
want "genie seal with a memory_view read exits 3" 3 gseal "$G4" T-9004
write_post "$G4" "$FINDINGS" toolu_write_g4
want "genie open refused after the stamp on a memory read" 1 /usr/bin/python3 -I "$GH" open --task T-9004 --evidence-dir "$G4"
want "genie check FAIL on the memory read" 1 /usr/bin/python3 -I "$GH" check --task T-9004 --evidence-dir "$G4"
genie_raw "$G2/raw-in-case.md" clean
want "genie seal refuses a raw file inside the case directory" 1 /usr/bin/python3 -I "$GH" seal --task T-9003 --evidence-dir "$G2" --raw "$G2/raw-in-case.md" --record "$REC/T-9003-genie.md"
command rm "$G2/raw-in-case.md"

echo "== forged and leaked cases"
F=$(new_case forged-stamp)
write_post "$F" "$FINDINGS" toolu_write_2
/usr/bin/python3 -I - "$F" <<'EOF'
import json, sys, pathlib
p = pathlib.Path(sys.argv[1]) / ".brief-stamp.json"
s = json.loads(p.read_text()); s["stamped_at"] = "2026-12-01T00:00:00Z"; p.write_text(json.dumps(s))
EOF
want "helper open refused with an edited stamp" 1 /usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$F"
pre "Read of the brief with an edited stamp" 2 "$(read_in / "$F/.brief/brief-$CASE.sealed")"
check_case "forged stamp (edited field, old HMAC)" FAIL "$F"

K=$(new_case own-key)
printf '%s' "$FINDINGS" > "$K/author-draft-pre-brief.md"
mkdir -p "$root/fake-state"
BRIEF_GUARD_STATE_DIR="$root/fake-state" BRIEF_LIB_DIR="$BRIEF_LIB_DIR" /usr/bin/python3 -I - "$K" <<'EOF'
import os, sys
sys.path.insert(0, os.environ["BRIEF_LIB_DIR"])
import brief_seal as s
k = s.load_key(); d = __import__("pathlib").Path(sys.argv[1])
s.write_stamp(d, s.make_stamp(k, d, tool_use_id="forged", tool="Write", agent_id="main"))
EOF
want "helper open with the author's own key cannot unseal" 1 env BRIEF_GUARD_STATE_DIR="$root/fake-state" /usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$K"
check_case "stamp forged with another key" FAIL "$K"

E=$(new_case bash-edit)
write_post "$E" "$FINDINGS" toolu_write_3
open_post "$E" >/dev/null
printf -- '- line added by Bash after the open\n' >> "$E/author-draft-pre-brief.md"
check_case "findings edited outside Write/Edit after the open" FAIL "$E"

P=$(new_case post-edit)
write_post "$P" "$FINDINGS" toolu_write_4
open_post "$P" >/dev/null
write_post "$P" "${FINDINGS}- Added after the brief, own words.\n" toolu_write_5
want "post-brief edit is in the audit log" 0 grep -q 'post-brief edit' "$P/.brief-audit.jsonl"
check_case "post-brief edit through Write (allowed, reported)" PASS "$P"

C=$(new_case canary-findings)
write_post "$C" "$FINDINGS" toolu_write_6
leak=$(open_post "$C")
write_post "$C" "${FINDINGS}${leak}" toolu_write_7
check_case "canary leaked into the findings" FAIL "$C"

O=$(new_case canary-output)
write_post "$O" "$FINDINGS" toolu_write_8
leak=$(open_post "$O")
printf '# Final output\n\n%s\n' "$leak" > "$root/final-output.md"
check_case "canary leaked into the final output" FAIL "$O" --output "$root/final-output.md"

A=$(new_case audit-cut)
write_post "$A" "$FINDINGS" toolu_write_9
open_post "$A" >/dev/null
/usr/bin/python3 -I - "$A" <<'EOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]) / ".brief-audit.jsonl"
lines = p.read_text().splitlines(); del lines[1]; p.write_text("\n".join(lines) + "\n")
EOF
check_case "audit log with a deleted line" FAIL "$A"

N=$(new_case fetch-leak)
post "$(jq -cn --arg s "$SID" --arg p "Run the fetch --evidence-dir $N" \
  '{session_id:$s, tool_use_id:"toolu_agent2", tool_name:"Agent", cwd:"/", tool_input:{subagent_type:"poirot-brief-fetch", prompt:$p},
    tool_response:{content:[{type:"text", text:"brief present: yes | file: x | case: 01990001 | label: linked\nThe brief says: zulu yankee xray"}]}}')"
check_case "fetch subagent returned brief text" FAIL "$N"

M=$(new_case fetch-suffix)
post "$(jq -cn --arg s "$SID" --arg p "Run the fetch --evidence-dir $M" \
  '{session_id:$s, tool_use_id:"toolu_agent3", tool_name:"Agent", cwd:"/", tool_input:{subagent_type:"poirot-brief-fetch", prompt:$p},
    tool_response:{content:[{type:"text", text:"brief present: yes | file: .brief/brief-01990001.sealed | comment: x | case: 01990001 | label: linked | The brief says zulu"}]}}')"
check_case "fetch subagent added text after a helper line" FAIL "$M"

Z=$(new_case stub-findings)
write_post "$Z" $'- stub\n' toolu_write_10
want "helper open refused on a stub findings file" 1 /usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$Z"
pre "Read of the brief with a stub findings file" 2 "$(read_in / "$Z/.brief/brief-$CASE.sealed")"

X=$(new_case stamp-copy)
printf '%s' "$FINDINGS" > "$X/author-draft-pre-brief.md"
cp "$D/.brief-stamp.json" "$X/.brief-stamp.json"
printf '%s' "$FINDINGS" > "$X/author-draft-pre-brief.md"
want "helper open refused with a stamp copied from another evidence dir" 1 /usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$X"

L=$(new_case legacy-name)
write_post "$L" "$FINDINGS" toolu_write_13 findings-pre-brief.md
text=$(open_post "$L")
[[ "$text" == *"zulu yankee"* ]] && ok "legacy findings-pre-brief.md unlocks the brief (read for one version)" || bad "legacy name did not unlock"
check_case "legacy findings name, stamped and clean" PASS "$L"

M2=$(new_case both-names)
printf '%s' "$FINDINGS" > "$M2/author-draft-pre-brief.md"
write_post "$M2" "$FINDINGS" toolu_write_14 findings-pre-brief.md
want "legacy Write does not stamp the new-name file (both present): open refused" 1 /usr/bin/python3 -I "$HELPER" open --case "$CASE" --evidence-dir "$M2"

T=$(new_case audit-tail)
write_post "$T" "$FINDINGS" toolu_write_11
open_post "$T" >/dev/null
/usr/bin/python3 -I - "$T" <<'EOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]) / ".brief-audit.jsonl"
lines = p.read_text().splitlines(); p.write_text("\n".join(lines[:-2]) + "\n")
EOF
check_case "audit log cut at the end (open lines dropped)" FAIL "$T"

R=$(new_case canary-notes)
write_post "$R" "$FINDINGS" toolu_write_12
leak=$(open_post "$R")
mkdir -p "$R/sub"; printf '%s\n' "$leak" > "$R/sub/notes.txt"
check_case "canary leaked into a nested notes file" FAIL "$R"

echo "== T-1084: a background fetch is checked at its SubagentHandback, not at the launch notice"
# launch_post DIR AGENT_ID: a background Agent call for the fetch agent succeeds with the launch notice
# (the toolUseResult shape of the Arca transcripts, 17-18 Dec 2026).
launch_post() {
  post "$(jq -cn --arg s "$SID" --arg p "Run the fetch for case $CASE --evidence-dir $1" --arg a "$2" \
    '{session_id:$s, tool_use_id:"toolu_launch", tool_name:"Agent", cwd:"/", agent_id:"agent-author", agent_type:"general-purpose",
      tool_input:{subagent_type:"poirot-brief-fetch", prompt:$p, run_in_background:true},
      tool_response:{isAsync:true, status:"async_launched", agentId:$a, description:"brief fetch", outputFile:"/tmp/x.output", canReadOutputFile:true}}')"
}
# handback_json AGENT_ID AGENT_TYPE MESSAGE: the PostToolUse input of the subagent's own SubagentHandback.
handback_json() {
  jq -cn --arg s "$SID" --arg a "$1" --arg y "$2" --arg m "$3" \
    '{session_id:$s, tool_use_id:"toolu_handback", tool_name:"SubagentHandback", cwd:"/", agent_id:$a, agent_type:$y,
      tool_input:{message:$m}, tool_response:{message:$m, success:true}}'
}
CLEAN_RETURN=$'brief present: yes | file: .brief/brief-01990001.sealed | comment: 2026-12-15T09:20:02.000+0000 | case: 01990001 | label: linked\ncomments: file comments-01990001.md | kept: 1 | brief comments removed: 1 | case: 01990001'
H1=$(new_case handback-clean)
launch_post "$H1" afetch01
want "launch notice logged as fetch-launch" 0 grep -q '"event": "fetch-launch"' "$H1/.brief-audit.jsonl"
want "launch notice not logged as a fetch return" 1 grep -q '"event": "fetch-return"' "$H1/.brief-audit.jsonl"
check_case "launched fetch with no handback yet" FAIL "$H1"
post "$(handback_json afetch01 poirot-brief-fetch "$CLEAN_RETURN")"
want "clean handback logged as fetch-return ok, kind handback" 0 grep -q '"event": "fetch-return".*"kind": "handback".*"result": "ok"\|"kind": "handback".*"event": "fetch-return".*"result": "ok"' "$H1/.brief-audit.jsonl"
check_case "clean handback after the launch" PASS "$H1"
H2=$(new_case handback-prose)
launch_post "$H2" afetch02
post "$(handback_json afetch02 poirot-brief-fetch "${CLEAN_RETURN}"$'\nThe brief says: zulu yankee xray')"
want "the audit line keeps the shape, not the text" 1 grep -q 'zulu' "$H2/.brief-audit.jsonl"
check_case "handback with extra prose after the helper lines" FAIL "$H2"
H3=$(new_case handback-other-type)
launch_post "$H3" afetch03
post "$(handback_json afetch03 general-purpose "${CLEAN_RETURN}")"
want "handback from another agent type is not logged" 1 grep -q '"event": "fetch-return"' "$H3/.brief-audit.jsonl"
check_case "launch whose only handback came from another agent type" FAIL "$H3"
hb=$(handback_json afetch99 poirot-brief-fetch "${CLEAN_RETURN}")
want "handback with no launch record exits 0 (PostToolUse never blocks)" 0 bash -c 'printf "%s" "$1" | bash "$2"' _ "$hb" "$POST"
H4=$(new_case foreground-fetch)
post "$(jq -cn --arg s "$SID" --arg p "Run the fetch --evidence-dir $H4" --arg t "$CLEAN_RETURN" \
  '{session_id:$s, tool_use_id:"toolu_fg", tool_name:"Agent", cwd:"/", tool_input:{subagent_type:"poirot-brief-fetch", prompt:$p},
    tool_response:{status:"completed", content:[{type:"text", text:$t}]}}')"
want "foreground result logged with kind agent-result" 0 grep -q '"kind": "agent-result"' "$H4/.brief-audit.jsonl"
check_case "foreground fetch with helper lines only" PASS "$H4"

echo "== wiring: the deployed settings register both hooks with the documented matchers"
S="${SETTINGS:-$HOME/.claude/settings.json}"
want "PreToolUse block-brief-order.sh with the full matcher" 0 jq -e '[.hooks.PreToolUse[] | select(.hooks[].command | endswith("block-brief-order.sh")) | .matcher] | index("Read|Grep|Glob|Edit|MultiEdit|Write|NotebookEdit|Bash|mcp__support-agent__list_support_case_comments") != null' "$S"
want "PostToolUse brief-guard-post.sh with the full matcher" 0 jq -e '[.hooks.PostToolUse[] | select(.hooks[].command | endswith("brief-guard-post.sh")) | .matcher] | index("Write|Edit|MultiEdit|Skill|Bash|Agent|Task|SubagentHandback") != null' "$S"

echo
echo "$pass passed, $fail failed"
command rm -r "$root"
exit $(( fail > 0 ))
