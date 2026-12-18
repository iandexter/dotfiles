#!/usr/bin/env python3
"""Hook logic for the Poirot brief guard (T-1056, hardened in T-1062).

Run by block-brief-order.sh (PreToolUse, mode `pre`) and brief-guard-post.sh (PostToolUse, mode `post`)
with the hook JSON on stdin. The primitives (key, seal, stamp, audit chain, arming) live in Poirot's
brief_seal.py, which brief_fetch.py also uses. This file finds that module in the deployed skill, or in
BRIEF_LIB_DIR (tests).

pre  : G1 directory rule for `.brief/`, protected guard files, the brief_fetch.py call form, and the G4
       comment-tool rule. Exit 2 with one stderr line blocks the call.
post : G2 stamp after a Write or Edit of the author draft (author-draft-pre-brief.md, or the legacy
       findings-pre-brief.md for one version), the open-cmd record, arming (G4), and
       the fetch-subagent return check. A background fetch is checked at its SubagentHandback, inside
       the subagent; its Agent launch notice is only logged (T-1084). Never blocks.
Names are matched case-insensitively (APFS) and against glob patterns, so `.BRIEF`, `.bri*` and
`brief-hook.k?` count. In Bash, a glob form counts only in a word the shell would expand (T-1074):
quoted text, heredoc bodies, here-strings and comments are text, unless the command re-parses them.
Names built at run time ($VAR, $(...), $'\\x..') are refused next to a `.b` name.
The Genie One record is sealed beside the brief by genie_record.py (T-1076), so the `.brief/` rule and
the helper call-form rule cover it too.
These are string rules on tool input: a same-user process can still read the key (see SKILL.md step 8).
Personal: the share manifest omits it. SSOT: ~/etc/dotfiles/.claude/hooks/ ; deployed by claude-build.
"""

from __future__ import annotations

import fnmatch
import json
import os
import re
import shlex
import sys
from pathlib import Path

LIB_DIR = Path(os.environ.get("BRIEF_LIB_DIR")
               or Path.home() / ".claude" / "skills" / "investigate-support" / "scripts")
# Mirrors brief_seal.py, so the rules still run when that module is absent on a host.
BRIEF_DIR = ".brief"
PROTECTED = ("brief-hook.key", ".brief-stamp.json", "brief-armed", ".brief-audit.head")
AUDIT_NAME = ".brief-audit.jsonl"
COMMENT_TOOL = "mcp__support-agent__list_support_case_comments"
HANDBACK_TOOL = "SubagentHandback"
LAUNCH_STATUS = "async_launched"
_GLOB = re.compile(r"[*?[]")
_DYNAMIC = re.compile(r"\$|\\|`")
_SEGMENT_SPLIT = re.compile(r"\|\||&&|[;|&\n]")
_PY_FIRST = re.compile(r"^\s*(?:\S*/)?(?:python[0-9.]*|pypy[0-9.]*|env|uv|pyenv)(?:\s|$)")
_IMPORT = re.compile(r"(?:import|from)\s+(?:brief_(?:seal|fetch)|genie_record)\b|"
                     r"(?:brief_(?:seal|fetch)|genie_record)\s+import|"
                     r"-m\s+(?:brief_(?:seal|fetch)|genie_record)\b|runpy|import_module")
_HELPER_CALL = re.compile(
    r"^\s*(?:\S*/)?python3?(?:\.\d+)?\s+(?:-I\s+)?\S*/brief_fetch\.py\s+(targets|fetch|comments|open|check)(?:\s|$)")
# The Genie record helper (T-1076): it seals the Genie One record beside the brief, under the same lock.
_GENIE_CALL = re.compile(
    r"^\s*(?:\S*/)?python3?(?:\.\d+)?\s+(?:-I\s+)?\S*/genie_record\.py\s+(seal|open|check)(?:\s|$)")
_TASK_ARG = re.compile(r"--task[= ]\s*(T-\d+)")
_EVIDENCE_ARG = re.compile(r"--evidence-dir[= ]\s*(\S+)")
_CASE_ARG = re.compile(r"--case[= ]\s*(\d{8})")
_REASON = r"[^|\n]+"
_HELPER_LINE = re.compile(
    r"^brief present: yes \| file: \.brief/brief-\d{8}\.sealed \| comment: [^|\n]+ \| case: \d{8} "
    r"\| label: (?:linked|similar, not linked)$"
    rf"|^brief present: no \| reason: {_REASON} \| case: \d{{8}} \| label: (?:linked|similar, not linked)$"
    r"|^comments: file comments-\d{8}\.md \| kept: \d+ \| brief comments removed: \d+ \| case: \d{8}$"
    rf"|^comments: none \| reason: {_REASON} \| case: \d{{8}}$")
_READ_ONLY_VERBS = ("cat", "head", "tail", "less", "wc", "jq", "grep", "rg")
# Commands that run their arguments or their stdin as shell, or match patterns themselves. Next to one
# of these, quoted text can still become a glob, so the whole command keeps the full glob rule.
_REPARSERS = frozenset((
    "eval", "exec", "source", "trap", "sh", "bash", "zsh", "dash", "ksh", "mksh", "fish", "csh", "tcsh",
    "ssh", "scp", "rsync", "find", "fd", "xargs", "parallel", "tar", "bsdtar", "zip", "unzip", "cpio",
    "compgen", "watch", "script", "su", "sudo", "doas", "osascript", "tmux", "screen", "expect", "at",
    "batch", "busybox", "pwsh"))
_WORD_BREAK = frozenset(" \t;|&()<>")
_GLOB_ESCAPE = {"*": "[*]", "?": "[?]", "[": "[[]"}


def block(reason: str) -> None:
    print(f"Blocked: brief guard. {reason}", file=sys.stderr)
    sys.exit(2)


def load_lib():
    sys.path.insert(0, str(LIB_DIR))
    import brief_seal  # noqa: E402  (deployed with the Poirot skill)
    return brief_seal


def unquote(text: str) -> str:
    # Quotes are dropped first so .br""ief and '.brief' still form one token (T-1056).
    return text.replace("'", "").replace('"', "")


def components(text: str) -> list[str]:
    return [c for c in text.replace("\\", "/").split("/") if c]


def component_is(comp: str, name: str, glob: bool = True) -> bool:
    """True when COMP is NAME ignoring case, or (with GLOB) a shell glob that matches NAME.

    A shell glob reaches a dot name only when it starts with a dot, and a bare `*` would match every
    name, so a glob counts only with a literal start of NAME: `.b*` or `.[b]rief`, `brief-h*`.
    """
    comp = comp.casefold()
    if comp == name:
        return True
    start = _first_glob(comp)
    if not glob or start is None or " " in comp:
        return False
    try:
        if not fnmatch.fnmatchcase(name, comp):
            return False
    except re.error:
        # A bracket the shell would not read as a range (for example `[k-b]`) is not a glob of NAME.
        return False
    prefix = comp[:start]
    return prefix.startswith(".") if name.startswith(".") else len(prefix) >= 2


def _first_glob(comp: str) -> int | None:
    """Index of the first glob character of COMP, skipping `[*]`, `[?]`, `[[]` (literal characters)."""
    i = 0
    while i < len(comp):
        if comp.startswith(tuple(_GLOB_ESCAPE.values()), i):
            i += 3
        elif comp[i] in "*?[":
            return i
        else:
            i += 1
    return None


def names(text: str, name: str, glob: bool = True) -> bool:
    """True when a path component of TEXT is NAME (see component_is)."""
    return any(component_is(comp, name, glob) for comp in components(text))


def mentions(text: str, name: str, glob: bool = True) -> bool:
    """`names`, plus NAME anywhere inside the text (for names that only the guard uses)."""
    return name in text.casefold() or names(text, name, glob)


def _heredoc_delimiter(command: str, i: int) -> tuple[str, bool, int]:
    """Read the delimiter word after `<<` or `<<-` at I. Return (delimiter, quoted, next index)."""
    n = len(command)
    while i < n and command[i] in " \t":
        i += 1
    out, quoted = [], False
    while i < n and command[i] not in _WORD_BREAK and command[i] != "\n":
        c = command[i]
        if c in "'\"":
            end = command.find(c, i + 1)
            if end < 0:
                return "", True, n
            out.append(command[i + 1:end])
            quoted, i = True, end + 1
        elif c == "\\" and i + 1 < n:
            out.append(command[i + 1])
            quoted, i = True, i + 2
        else:
            out.append(c)
            i += 1
    return "".join(out), quoted, i


def _skip_heredocs(command: str, i: int, pending: list) -> int | None:
    """Skip the heredoc bodies that start at I. None when a body would run a command substitution."""
    lines = command[i:].split("\n")
    used = 0
    for delimiter, strip_tabs, quoted in pending:
        body = []
        while used < len(lines):
            line = lines[used]
            used += 1
            if (line.lstrip("\t") if strip_tabs else line) == delimiter:
                break
            body.append(line)
        text = "\n".join(body)
        # An unquoted delimiter expands $(...) and backticks in the body; those run shell with globbing.
        if not quoted and ("$(" in text or "`" in text):
            return None
    return i + len("\n".join(lines[:used])) + (1 if used < len(lines) else 0)


def shell_glob_words(command: str) -> list[str] | None:
    """The words of COMMAND that the shell expands as globs, as fnmatch patterns (T-1074).

    Quoted characters stay literal (`*` becomes `[*]`). Quoted strings, heredoc bodies, here-strings
    and comments are not pathname-expanded by the shell, so their text never forms a glob word. Return
    None when the command holds a construct whose expansion the hook cannot read: an unquoted `$`,
    a backtick, `$(...)` inside double quotes or an unquoted-delimiter heredoc, a word that names a
    re-parsing command (_REPARSERS), or an unterminated quote. The caller then keeps the full rule.
    """
    words: list[str] = []
    literals: list[str] = []
    pattern: list[str] = []
    literal: list[str] = []
    state = {"in_word": False, "here_string": False, "has_glob": False}
    pending: list = []

    def add(char: str, quoted: bool) -> None:
        state["in_word"] = True
        literal.append(char)
        if quoted:
            pattern.append(_GLOB_ESCAPE.get(char, char))
        else:
            pattern.append(char)
            state["has_glob"] = state["has_glob"] or char in "*?["

    def flush() -> None:
        if state["in_word"]:
            literals.append("".join(literal))
            if state["here_string"]:
                state["here_string"] = False
            elif state["has_glob"]:
                words.append("".join(pattern))
        pattern.clear()
        literal.clear()
        state.update(in_word=False, has_glob=False)

    i, n = 0, len(command)
    while i < n:
        c = command[i]
        if c == "\\":
            if command[i + 1:i + 2] == "\n":
                i += 2
                continue
            add(command[i + 1] if i + 1 < n else c, True)
            i += 2
        elif c == "'":
            end = command.find("'", i + 1)
            if end < 0:
                return None
            state["in_word"] = True
            for char in command[i + 1:end]:
                add(char, True)
            i = end + 1
        elif c == '"':
            j = i + 1
            chars = []
            while j < n and command[j] != '"':
                if command[j] == "\\" and j + 1 < n and command[j + 1] in '$`"\\\n':
                    chars.append(command[j + 1])
                    j += 2
                    continue
                chars.append(command[j])
                j += 1
            if j >= n or "$(" in command[i:j] or "`" in command[i:j]:
                return None
            state["in_word"] = True
            for char in chars:
                add(char, True)
            i = j + 1
        elif c in "$`":
            return None
        elif c == "#" and not state["in_word"]:
            end = command.find("\n", i)
            i = n if end < 0 else end
        elif c == "\n":
            flush()
            i += 1
            if pending:
                skipped = _skip_heredocs(command, i, pending)
                if skipped is None:
                    return None
                i = skipped
                pending.clear()
        elif command.startswith("<<<", i):
            flush()
            state["here_string"] = True
            i += 3
        elif command.startswith("<<", i):
            flush()
            i += 2
            strip_tabs = command[i:i + 1] == "-"
            delimiter, quoted, i = _heredoc_delimiter(command, i + strip_tabs)
            if not delimiter:
                return None
            pending.append((delimiter, strip_tabs, quoted))
        elif c in _WORD_BREAK:
            flush()
            i += 1
        else:
            add(c, False)
            i += 1
    flush()
    if any(Path(word).name in _REPARSERS for word in literals):
        return None
    return words


def bash_globs(command: str, plain: str, pieces: list[str]) -> tuple[list[str], list[str]]:
    """Texts the glob rule checks: (for guard-file names, for the `.brief` directory rule).

    Without a readable command (shell_glob_words returns None) both lists are the T-1062 inputs, so the
    rule is unchanged there. Otherwise only real shell glob words count (T-1074).
    """
    words = shell_glob_words(command)
    if words is None:
        return [plain] + pieces, pieces
    return words, words


def path_fields(tool: str, tool_input: dict) -> list[str]:
    keys = {"Read": ("file_path",), "Write": ("file_path",), "Edit": ("file_path",),
            "MultiEdit": ("file_path",), "NotebookEdit": ("notebook_path",),
            "Grep": ("path", "glob"), "Glob": ("pattern", "path")}.get(tool, ())
    return [str(tool_input[k]) for k in keys if isinstance(tool_input.get(k), str)]


def resolve(path: str, cwd: str) -> str:
    if path.startswith("~/"):
        path = str(Path.home()) + path[1:]
    return path if path.startswith("/") else f"{cwd.rstrip('/')}/{path}"


def bash_tokens(command: str) -> list[str]:
    try:
        return shlex.split(unquote(command), comments=False, posix=True)
    except ValueError:
        return unquote(command).split()


def caller(data: dict) -> tuple[str, str | None, str]:
    return str(data.get("session_id") or ""), data.get("agent_id"), str(data.get("agent_type") or "")


def skill_name(tool_input: dict) -> str:
    for key in ("skill", "command", "name"):
        value = tool_input.get(key)
        if isinstance(value, str) and value.split():
            return value.split()[0].lstrip("/").split(":")[-1].casefold()
    return ""


def audit(lib, key, evidence_dir: Path, actor: str, event: str, **fields) -> None:
    """Log to an evidence directory only. A failed write never decides the call."""
    if not lib.is_evidence_dir(evidence_dir):
        return
    try:
        lib.audit_append(key, evidence_dir, actor, event, **fields)
    except OSError:
        pass


# ---- pre ----------------------------------------------------------------------------------------

def pre(data: dict) -> None:
    tool = str(data.get("tool_name") or "")
    tool_input = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
    cwd = str(data.get("cwd") or "/")
    command = str(tool_input.get("command") or "") if tool == "Bash" else ""
    plain = unquote(command)
    pieces = bash_tokens(command) if tool == "Bash" else path_fields(tool, tool_input)
    # Glob matches count only on these texts. For tool path fields they are the fields themselves.
    globs, dir_globs = bash_globs(command, plain, pieces) if tool == "Bash" else (pieces, pieces)

    protected_rules(tool, plain, pieces, globs)
    if tool == "Bash":
        helper_rules(plain)

    try:
        lib = load_lib()
    except ImportError:
        if tool != COMMENT_TOOL and any(names(p, BRIEF_DIR) for p in pieces):
            block("brief_seal.py is not deployed, so the guard cannot check the stamp.")
        return  # No Poirot on this host, so no caller can be armed.

    if tool == COMMENT_TOOL:
        comment_rule(lib, data)
        return
    # A Bash word without "/" is text, not a path (commit messages, echo), so only path-like words count.
    # Literal names count in every token; glob forms only in dir_globs (shell glob words, T-1074).
    candidates = {p: False for p in pieces if names(p, BRIEF_DIR, False)}
    for g in dir_globs:
        if g not in candidates and names(g, BRIEF_DIR):
            candidates[g] = True
    for piece, glob in candidates.items():
        if tool == "Bash" and "/" not in piece:
            continue
        parts = Path(resolve(piece, cwd)).parts
        index = next(i for i, c in enumerate(parts) if component_is(c, BRIEF_DIR, glob))
        directory_rule(lib, data, tool, Path(*parts[:index]))


def protected_rules(tool: str, plain: str, pieces: list[str], globs: list[str]) -> None:
    """Literal guard names count anywhere in the call; their glob forms only in GLOBS (T-1074)."""
    texts = [plain] + pieces if tool == "Bash" else pieces
    def named(name: str) -> bool:
        return any(mentions(t, name, False) for t in texts) or any(names(g, name) for g in globs)
    for name in PROTECTED:
        if named(name):
            block(f"The call names a guard file ({name}). Only the hooks and brief_fetch.py touch it.")
    if tool not in ("Read", "Grep") and named(AUDIT_NAME) and not read_only_bash(tool, plain):
        block(f"The call names the audit log ({AUDIT_NAME}). It is append-only; reading it is allowed.")
    if tool == "Bash":
        for token in pieces:
            for comp in components(token):
                if comp.casefold().startswith(".b") and _DYNAMIC.search(comp):
                    block("The command builds a `.b...` name at run time, so the guard cannot check it.")


def read_only_bash(tool: str, plain: str) -> bool:
    if tool != "Bash" or re.search(r">|\btee\b|-i\b|\bdd\b", plain):
        return False
    return all(seg.split()[0] in _READ_ONLY_VERBS for seg in _SEGMENT_SPLIT.split(plain) if seg.split())


def helper_rules(plain: str) -> None:
    for segment in _SEGMENT_SPLIT.split(plain):
        low = segment.casefold()
        genie = "genie_record" in low
        if "brief_seal" not in low and "brief_fetch" not in low and not genie:
            continue
        if _IMPORT.search(segment):
            block("brief_seal, brief_fetch and genie_record are not imported by hand. Run the helper with a "
                  "subcommand.")
        if genie and _PY_FIRST.match(segment) and not _GENIE_CALL.match(segment):
            block("Run genie_record.py only as `python -I <path>/genie_record.py <subcommand> ...`.")
        if not genie and _PY_FIRST.match(segment) and not _HELPER_CALL.match(segment):
            block("Run brief_fetch.py only as `python -I <path>/brief_fetch.py <subcommand> ...`.")


def directory_rule(lib, data: dict, tool: str, directory: Path) -> None:
    try:
        key = lib.load_key()
    except lib.KeyFileError as exc:
        block(f"The hook key is unusable ({exc}).")
    state = lib.unlock_state(key, directory)
    _, agent_id, agent_type = caller(data)
    fields = dict(tool=tool, tool_use_id=data.get("tool_use_id"), agent_id=agent_id, agent_type=agent_type)
    if state.ok:
        audit(lib, key, directory, "hook-pre", "brief-path", decision="allow", **fields)
        return
    audit(lib, key, directory, "hook-pre", "brief-path", decision="deny", detail=state.reason, **fields)
    block(f"The brief stays locked until the harness stamps {lib.FINDINGS_FILE} ({state.reason}). "
          "Write the findings with the Write or Edit tool, then run brief_fetch.py open.")


def comment_rule(lib, data: dict) -> None:
    session_id, agent_id, agent_type = caller(data)
    if agent_type == lib.FETCH_AGENT:
        return
    try:
        key = lib.load_key()
    except lib.KeyFileError as exc:
        block(f"The hook key is unusable ({exc}).")
    record = lib.read_arm(key, session_id, agent_id)
    if record is None:
        return
    for directory in record.get("evidence_dirs", []):
        audit(lib, key, Path(directory), "hook-pre", "comment-tool", decision="deny",
              tool_use_id=data.get("tool_use_id"), agent_id=agent_id, agent_type=agent_type)
    block(f"This Poirot author may not call the comment list: it returns the brief. Spawn the "
          f"{lib.FETCH_AGENT} subagent, then read comments-<case>.md.")


# ---- post ---------------------------------------------------------------------------------------

def post(data: dict) -> None:
    tool = str(data.get("tool_name") or "")
    tool_input = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
    lib = load_lib()
    key = lib.load_key()
    session_id, agent_id, agent_type = caller(data)
    fields = dict(tool_use_id=data.get("tool_use_id"), agent_id=agent_id, agent_type=agent_type)

    if tool in ("Write", "Edit", "MultiEdit"):
        path = Path(str(tool_input.get("file_path") or ""))
        # Stamp only the file that unlocks the brief. With both names present, a Write of the legacy name
        # must not stamp the new-name file, which may have been written by Bash.
        if (path.name in lib.FINDINGS_NAMES and path.parent.is_dir() and not path.is_symlink()
                and lib.findings_path(path.parent).name == path.name):
            stamp_findings(lib, key, path.parent, tool, data, fields)
    elif tool == "Skill" and skill_name(tool_input) == lib.SKILL_NAME:
        lib.arm(key, session_id, agent_id, None)
    elif tool == "Bash":
        command = str(tool_input.get("command") or "")
        for segment in _SEGMENT_SPLIT.split(command):
            match = _HELPER_CALL.match(segment)
            directory = _EVIDENCE_ARG.search(segment)
            genie = _GENIE_CALL.match(segment)
            if genie and directory and genie.group(1) == "open":
                record_open_cmd(lib, key, data, segment, directory.group(1), fields)
                continue
            if not match or not directory:
                continue
            evidence_dir = Path(resolve(unquote(directory.group(1)), str(data.get("cwd") or "/")))
            if match.group(1) == "targets":
                lib.arm(key, session_id, agent_id, evidence_dir)
                audit(lib, key, evidence_dir, "hook-post", "arm", **fields)
            elif match.group(1) == "open":
                case = _CASE_ARG.search(segment)
                response = data.get("tool_response")
                stdout = response.get("stdout", "") if isinstance(response, dict) else str(response or "")
                audit(lib, key, evidence_dir, "hook-post", "open-cmd", case=case.group(1) if case else "-",
                      result="read" if str(stdout).strip() else "empty", **fields)
    elif tool in ("Agent", "Task") and tool_input.get("subagent_type") == lib.FETCH_AGENT:
        check_fetch_return(lib, key, data, tool_input, fields)
    elif tool == HANDBACK_TOOL and agent_type == lib.FETCH_AGENT:
        check_fetch_handback(lib, key, data, tool_input, fields)


def record_open_cmd(lib, key, data: dict, segment: str, directory: str, fields: dict) -> None:
    """Harness-side line for a Genie record open, next to the helper's own `open` line (T-1076)."""
    evidence_dir = Path(resolve(unquote(directory), str(data.get("cwd") or "/")))
    task = _TASK_ARG.search(segment)
    response = data.get("tool_response")
    stdout = response.get("stdout", "") if isinstance(response, dict) else str(response or "")
    audit(lib, key, evidence_dir, "hook-post", "genie-open-cmd", task=task.group(1) if task else "-",
          result="read" if str(stdout).strip() else "empty", **fields)


def stamp_findings(lib, key, evidence_dir: Path, tool: str, data: dict, fields: dict) -> None:
    """Restamp until the first open; after it, keep the stamp and log the edit."""
    entries, _ = lib.audit_read(key, evidence_dir)
    # The same file make_stamp hashes, so a legacy-named draft still matches its stamp.
    sha = lib.sha256_file(lib.findings_path(evidence_dir))
    if lib.opened(entries):
        audit(lib, key, evidence_dir, "hook-post", "post-brief edit", sha256=sha, tool=tool, **fields)
        return
    try:
        had_stamp = lib.read_stamp(evidence_dir) is not None
    except lib.SealError:
        had_stamp = True
    stamp = lib.make_stamp(key, evidence_dir, tool_use_id=str(data.get("tool_use_id") or ""), tool=tool,
                           agent_id=str(fields.get("agent_id") or "main"))
    lib.write_stamp(evidence_dir, stamp)
    # The stamp's audit line goes in even before a plan exists: check needs it to trust the stamp.
    lib.audit_append(key, evidence_dir, "hook-post", "restamp" if had_stamp else "stamp", sha256=sha,
                     tool=tool, **fields)


def response_text(response) -> str:
    """Return the text a subagent handed back. [Unverified] shape: a string, a list of content blocks,
    or an object with `content` or `result`. Anything else is serialised, so it fails the line check."""
    if isinstance(response, str):
        return response
    if isinstance(response, dict):
        if isinstance(response.get("content"), list):
            return response_text(response["content"])
        for key in ("result", "output", "text"):
            if isinstance(response.get(key), str):
                return response[key]
    if isinstance(response, list):
        return "\n".join(response_text(b) if not isinstance(b, dict) or b.get("type") != "text"
                         else str(b.get("text", "")) for b in response)
    return json.dumps(response)


def launched_agent(response) -> str | None:
    """The agent id of a background subagent launch notice, or None when RESPONSE is a finished result.

    Shape from the harness transcripts of 17-18 Dec 2026 (T-1080, T-1084): a dict with `isAsync` true,
    `status` "async_launched" and `agentId`. That agent id is the `agent_id` of the subagent's own hooks.
    """
    if (isinstance(response, dict) and response.get("isAsync") is True
            and response.get("status") == LAUNCH_STATUS and isinstance(response.get("agentId"), str)
            and response["agentId"]):
        return response["agentId"]
    return None


def return_shape(text: str) -> tuple[list[str], dict]:
    """Split TEXT into its non-helper lines and the audit fields that describe its shape (no text)."""
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    bad = [line for line in lines if not _HELPER_LINE.match(line)]
    kinds = ["brief" if line.startswith("brief present:") and line not in bad
             else "comments" if line.startswith("comments:") and line not in bad else "other" for line in lines]
    return bad, dict(result="nonconforming" if bad else "ok", lines=len(bad), total=len(lines),
                     shape=",".join(kinds) or "empty")


def warn_bad(lib, bad: list[str], what: str) -> None:
    if bad:
        print(f"brief guard: the {lib.FETCH_AGENT} {what} has {len(bad)} line(s) that are not helper lines; "
              "brief_fetch.py check will FAIL.", file=sys.stderr)


def check_fetch_return(lib, key, data: dict, tool_input: dict, fields: dict) -> None:
    """Log the Agent result of a fetch call. A background launch is bound to its evidence dirs (T-1084).

    The launch notice is not the return, so it is logged as `fetch-launch`, and the launched agent id is
    bound to the evidence directories with an arm record keyed by (session, that agent id). The fetch
    agent's comment calls do not read arm records (comment_rule exempts it), so the record only tells
    check_fetch_handback where to log. A finished (foreground) result is checked here, as before.
    """
    cwd = str(data.get("cwd") or "/")
    dirs = sorted({resolve(unquote(m), cwd) for m in _EVIDENCE_ARG.findall(str(tool_input.get("prompt") or ""))})
    response = data.get("tool_response")
    agent = launched_agent(response)
    if agent is not None:
        session_id = caller(data)[0]
        for directory in dirs:
            if lib.is_evidence_dir(Path(directory)):
                lib.arm(key, session_id, agent, Path(directory))
            audit(lib, key, Path(directory), "hook-post", "fetch-launch", fetch_agent_id=agent, **fields)
        return
    bad, shape = return_shape(response_text(response))
    for directory in dirs:
        audit(lib, key, Path(directory), "hook-post", "fetch-return", kind="agent-result", **shape, **fields)
    warn_bad(lib, bad, "result")


def check_fetch_handback(lib, key, data: dict, tool_input: dict, fields: dict) -> None:
    """Check the real return of a background fetch agent: its SubagentHandback message (T-1084).

    PostToolUse fires for SubagentHandback inside the subagent, with that agent's agent_id and agent_type
    (hook_success attachments in the 6 fetch transcripts of 17-18 Dec 2026). The evidence directories
    come from the arm record written at launch. With no record, nothing can be logged; check then fails
    the launch for want of a handback.
    """
    message = tool_input.get("message")
    if not isinstance(message, str):
        response = data.get("tool_response")
        message = response.get("message") if isinstance(response, dict) else None
    bad, shape = return_shape(message if isinstance(message, str) else "")
    session_id, agent_id, _ = caller(data)
    record = lib.read_arm(key, session_id, agent_id) if agent_id else None
    dirs = list(record.get("evidence_dirs", [])) if record else []
    for directory in dirs:
        audit(lib, key, Path(directory), "hook-post", "fetch-return", kind="handback", **shape, **fields)
    if not dirs:
        print(f"brief guard: no launch record for {lib.FETCH_AGENT} agent {agent_id or '-'}; its handback "
              "is not logged, so brief_fetch.py check will FAIL the launch.", file=sys.stderr)
    warn_bad(lib, bad, "handback")


def main(argv: list[str]) -> int:
    mode = argv[1] if len(argv) > 1 else ""
    raw = sys.stdin.read()
    try:
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError("not an object")
    except ValueError:
        if mode == "pre":
            block("The hook cannot parse the tool input, so it cannot check the brief guard.")
        return 1
    if mode == "pre":
        pre(data)
        return 0
    if mode == "post":
        try:
            post(data)
        except ImportError:
            return 0  # No Poirot on this host: nothing to stamp or arm.
        return 0
    print("usage: brief-guard.py pre|post < hook-json", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
