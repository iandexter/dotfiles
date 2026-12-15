#!/usr/bin/env python3
"""PreToolUse helper: block enrolled PII terms in writes and commands (spec P0d, D92).

Usage (from a hook, with the hook's JSON on stdin):
  python3 -I pii-hook.py write    Write/Edit: checks the destination path and the
                                  resulting file text, unless the destination is a
                                  Coredump checkout's content/ or the private/ folder.
  python3 -I pii-hook.py bash     Bash: checks the command text, raw and composed.

Work roots: "work_roots" in the config (default empty) lists work trees the check skips.
Write/Edit under a work root is allowed. Bash is allowed when cwd is under a work root and
the command text does not name "coredump". A root that overlaps the coredump repo fails closed.

Exit 0 = allow, 2 = block (reason on stdout, never the term itself).

States: no config, or "enabled": false -> allow. Once enabled, every error blocks:
a missing tool, key or list, a list that fails its MAC, bad input, over-size input,
or a check that runs past its deadline. The checker is the repo's
tools/pii_terms.py, which holds the normalization and the allow list.

SSOT: ~/etc/dotfiles/.claude/hooks/pii-hook.py ; deployed by claude-build.
Personal: the share manifest omits it.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(os.environ.get("HOME", "~")).expanduser() / "projects" / "coredump"
CONFIG = ROOT / "private" / "pii.json"
TOOL = ROOT / "tools" / "pii_terms.py"
MAX_BYTES = 1 << 20
DEADLINE = 8  # seconds; the hook's own limit in settings.json is 10


def allow() -> None:
    sys.exit(0)


def block(reason: str) -> None:
    print(reason)
    sys.exit(2)


def same_repo(d: Path) -> bool:
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    try:
        out = subprocess.run(["git", "-C", str(d), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                             capture_output=True, text=True, timeout=3, env=env)
        return out.returncode == 0 and Path(out.stdout.strip()).resolve() == (ROOT / ".git").resolve()
    except (OSError, subprocess.SubprocessError):
        return False  # not exempt: the text gets checked


def real_destination(path: str) -> Path:
    """Resolve through the nearest existing ancestor, so new files and symlinked parents count."""
    p = Path(path)
    if not p.is_absolute():
        p = Path.cwd() / p
    rest: list[str] = []
    while not p.exists() and not p.is_symlink() and p != p.parent:
        rest.insert(0, p.name)
        p = p.parent
    return p.resolve().joinpath(*rest)


def work_roots(cfg: dict) -> list[Path]:
    """Read "work_roots" from the config (default empty). Fails closed on a bad list or an overlap with the repo."""
    raw = cfg.get("work_roots", [])
    if not isinstance(raw, list) or not all(isinstance(r, str) and r for r in raw):
        block("PII term guard: work_roots must be a list of paths.")
    repo = ROOT.resolve()
    roots = [Path(r).expanduser().resolve() for r in raw]
    for r in roots:
        if r == repo or repo in r.parents or r in repo.parents:
            block("PII term guard: a work root overlaps the coredump repo; fix work_roots.")
    return roots


def under_work_root(path: str, roots: list[Path]) -> bool:
    """True when the path resolves under a work root. A path with '..' never qualifies."""
    if not path or ".." in Path(path).parts:
        return False
    real = real_destination(path)
    return any(r == real or r in real.parents for r in roots)


def exempt(path: str) -> bool:
    real = real_destination(path)
    private = (ROOT / "private").resolve()
    if real == private or private in real.parents:
        return True
    for a in real.parents:
        if a.name == "content" and same_repo(a.parent):
            return True
    return False


def write_text(ti: dict) -> str:
    path = ti.get("file_path", "")
    if "old_string" in ti:  # Edit: check the file as it will be, not only the fragment
        try:
            with open(path, "rb") as f:
                current = f.read(MAX_BYTES + 1).decode("utf-8", errors="replace")
        except FileNotFoundError:
            current = ""
        old, new = ti.get("old_string", ""), ti.get("new_string", "")
        if old and old in current:
            body = current.replace(old, new) if ti.get("replace_all") else current.replace(old, new, 1)
        else:
            body = current + "\n" + new
    else:
        body = ti.get("content", "")
    return path + "\n" + body


def bash_text(ti: dict) -> str:
    raw = ti.get("command", "")
    composed = raw.replace("\\\n", "")
    composed = composed.replace("'", "").replace('"', "")
    # Decode %XX only. Stray % (printf '%s', date +%Y) is ordinary shell, not an encoding.
    composed = unquote(composed) if re.search(r"%[0-9A-Fa-f]{2}", composed) else composed
    return raw + "\n" + composed


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if not CONFIG.exists():
        allow()
    try:
        cfg = json.loads(CONFIG.read_text())
        enabled = cfg.get("enabled") is True
    except (OSError, ValueError, AttributeError):
        block("PII term guard: config unreadable.")
    if not enabled:
        allow()
    roots = work_roots(cfg)
    if not TOOL.exists():
        block("PII term guard: tools/pii_terms.py is missing from the main checkout.")
    try:
        data = json.load(sys.stdin)
        ti = data.get("tool_input") or {}
    except (ValueError, AttributeError):
        block("PII term guard: hook input unreadable.")
    if mode == "write":
        path = ti.get("file_path", "")
        if exempt(path) or under_work_root(path, roots):
            allow()
        text = write_text(ti)
    elif mode == "bash":
        text = bash_text(ti)
        if under_work_root(data.get("cwd", ""), roots) and "coredump" not in text.lower():
            allow()
    else:
        block("PII term guard: unknown mode.")
    data_bytes = text.encode("utf-8", errors="replace")
    if len(data_bytes) > MAX_BYTES:
        block("PII term guard: input over 1 MiB; split it.")
    env = {k: v for k, v in os.environ.items() if k != "PII_FAULT"}
    try:
        res = subprocess.run([sys.executable, "-I", str(TOOL), "--config", str(CONFIG), "check", "--stdin"],
                             input=data_bytes, capture_output=True, timeout=DEADLINE, env=env)
    except subprocess.TimeoutExpired:
        block("PII term guard: the check ran past its deadline.")
    except OSError:
        block("PII term guard: could not run the checker.")
    if res.returncode == 0:
        allow()
    if res.returncode == 1:
        where = res.stdout.decode(errors="replace").splitlines()[0] if res.stdout else "match"
        what = "the destination path or file text" if mode == "write" else "the command"
        block(f"an enrolled PII term is in {what} ({where}; line 1 is the path or the raw command). "
              "Write it under content/ or private/, or rephrase.")
    block(f"PII term guard: the check failed (exit {res.returncode}); protection fails closed.")


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception:  # fail closed
        print("PII term guard: unexpected error; protection fails closed.")
        sys.exit(2)
