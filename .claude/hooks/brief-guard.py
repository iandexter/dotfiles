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
       the fetch-subagent return check. Never blocks.
Names are matched case-insensitively (APFS) and against glob patterns, so `.BRIEF`, `.bri*` and
`brief-hook.k?` count. Names built at run time ($VAR, $(...), $'\\x..') are refused next to a `.b` name.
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
_GLOB = re.compile(r"[*?[]")
_DYNAMIC = re.compile(r"\$|\\|`")
_SEGMENT_SPLIT = re.compile(r"\|\||&&|[;|&\n]")
_PY_FIRST = re.compile(r"^\s*(?:\S*/)?(?:python[0-9.]*|pypy[0-9.]*|env|uv|pyenv)(?:\s|$)")
_IMPORT = re.compile(r"(?:import|from)\s+brief_(?:seal|fetch)\b|brief_(?:seal|fetch)\s+import|"
                     r"-m\s+brief_(?:seal|fetch)\b|runpy|import_module")
_HELPER_CALL = re.compile(
    r"^\s*(?:\S*/)?python3?(?:\.\d+)?\s+(?:-I\s+)?\S*/brief_fetch\.py\s+(targets|fetch|comments|open|check)(?:\s|$)")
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


def component_is(comp: str, name: str) -> bool:
    """True when COMP is NAME ignoring case, or a shell glob that matches NAME.

    A shell glob reaches a dot name only when it starts with a dot, and a bare `*` would match every
    name, so a glob counts only with a literal start of NAME: `.b*` or `.[b]rief`, `brief-h*`.
    """
    comp = comp.casefold()
    if comp == name:
        return True
    match = _GLOB.search(comp)
    if not match or " " in comp:
        return False
    try:
        if not fnmatch.fnmatchcase(name, comp):
            return False
    except re.error:
        # A bracket the shell would not read as a range (for example `[k-b]`) is not a glob of NAME.
        return False
    prefix = comp[:match.start()]
    return prefix.startswith(".") if name.startswith(".") else len(prefix) >= 2


def names(text: str, name: str) -> bool:
    """True when a path component of TEXT is NAME (see component_is)."""
    return any(component_is(comp, name) for comp in components(text))


def mentions(text: str, name: str) -> bool:
    """`names`, plus NAME anywhere inside the text (for names that only the guard uses)."""
    return name in text.casefold() or names(text, name)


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

    protected_rules(tool, plain, pieces)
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
    paths = [p for p in pieces if names(p, BRIEF_DIR) and (tool != "Bash" or "/" in p)]
    for piece in dict.fromkeys(paths):
        parts = Path(resolve(piece, cwd)).parts
        index = next(i for i, c in enumerate(parts) if component_is(c, BRIEF_DIR))
        directory_rule(lib, data, tool, Path(*parts[:index]))


def protected_rules(tool: str, plain: str, pieces: list[str]) -> None:
    texts = [plain] + pieces if tool == "Bash" else pieces
    for text in texts:
        for name in PROTECTED:
            if mentions(text, name):
                block(f"The call names a guard file ({name}). Only the hooks and brief_fetch.py touch it.")
        if tool not in ("Read", "Grep") and mentions(text, AUDIT_NAME) and not read_only_bash(tool, plain):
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
        if "brief_seal" not in low and "brief_fetch" not in low:
            continue
        if _IMPORT.search(segment):
            block("brief_seal and brief_fetch are not imported by hand. Run brief_fetch.py with a subcommand.")
        if _PY_FIRST.match(segment) and not _HELPER_CALL.match(segment):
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


def check_fetch_return(lib, key, data: dict, tool_input: dict, fields: dict) -> None:
    text = response_text(data.get("tool_response"))
    bad = [line for line in text.splitlines() if line.strip() and not _HELPER_LINE.match(line.strip())]
    result = "nonconforming" if bad else "ok"
    cwd = str(data.get("cwd") or "/")
    dirs = {resolve(unquote(m), cwd) for m in _EVIDENCE_ARG.findall(str(tool_input.get("prompt") or ""))}
    for directory in dirs:
        audit(lib, key, Path(directory), "hook-post", "fetch-return", result=result, lines=len(bad), **fields)
    if bad:
        print(f"brief guard: the {lib.FETCH_AGENT} result has {len(bad)} line(s) that are not helper lines; "
              "brief_fetch.py check will FAIL.", file=sys.stderr)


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
