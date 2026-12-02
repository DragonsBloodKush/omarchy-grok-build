#!/usr/bin/env python3
"""Read Grok Build's local state for the bar, the resume picker and quick dispatch.

Everything here is local and read-only toward Grok: no network, no credentials,
never a write under ~/.grok except through the opt-in hook file that
`integrate.py add hooks` installs. Formats were taken from Grok Build's own
source (github.com/xai-org/grok-build) and its bundled docs (~/.grok/docs):

  ~/.grok/active_sessions.json   [{"session_id","pid","cwd","opened_at"}], open TUI
                                 sessions; a crashed one stays until the next start,
                                 so dead PIDs are filtered here.
  ~/.grok/sessions/<enc-cwd>/<id>/summary.json
                                 {"info":{"id","cwd"}, "generated_title", "session_summary",
                                  "updated_at", "last_active_at", "session_kind", "hidden", ...}
  ~/.grok/sessions/<enc-cwd>/<id>/usage.json
                                 {"turns":[{"turnNumber","endedAt", tokens..., "modelUsage":{...}}]}
                                 one row per finished turn; a fork repeats its parent's rows.

"Waiting for input" is never written to disk by Grok (it lives in memory, see
pending_interaction.rs), so it comes from the optional Notification hook below.

Commands:
  status [--json]            running / waiting / dispatched counts and today's tokens
  sessions [--limit N]       recent sessions, newest first (JSON lines)
  projects [--limit N] [--first DIR]
                             recent git projects, newest first (JSON lines)
  focused-cwd                cwd of the shell in the focused terminal window, or nothing
  hook                       the Grok hook entry point (reads one event on stdin)
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

MARK = "omarchy-grok-build"
HOME = Path(os.environ.get("HOME") or Path.home())
GROK_HOME = Path(os.environ.get("GROK_HOME") or HOME / ".grok")
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config")
STATE = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local" / "state") / MARK
JOBS = STATE / "jobs"
ATTENTION = STATE / "attention"
TOKENS_CACHE = STATE / "tokens-cache.json"
SAFE_ID = re.compile(r"^[A-Za-z0-9._-]{1,128}$")
MAX_JSON = 4 * 1024 * 1024  # never slurp a runaway file


# --------------------------------------------------------------------------
# small helpers
# --------------------------------------------------------------------------
def read_json(path: Path):
    try:
        with open(path, "rb") as fh:
            data = fh.read(MAX_JSON + 1)
        if len(data) > MAX_JSON:
            return None
        return json.loads(data)
    except (OSError, ValueError):
        return None


def count(value) -> int:
    """A token count from disk: a plain non-negative number, else 0."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return 0
    if value != value or value < 0 or value > 1e15:
        return 0
    return int(value)


def parse_time(value) -> datetime | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


def pid_alive(pid) -> bool:
    if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def pid_is(pid: int, needle: str) -> bool:
    """Guard against PID reuse: the process must still look like what we expect."""
    try:
        cmdline = Path(f"/proc/{pid}/cmdline").read_bytes()
    except OSError:
        return pid_alive(pid)  # no /proc: best effort
    return needle.encode() in cmdline


# --------------------------------------------------------------------------
# config (optional ~/.config/omarchy-grok-build/config, KEY=VALUE, never sourced)
# --------------------------------------------------------------------------
def config() -> dict[str, str]:
    out: dict[str, str] = {}
    path = CONFIG / MARK / "config"
    try:
        text = path.read_text()
    except OSError:
        return out
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        out[key.strip()] = value
    return out


# --------------------------------------------------------------------------
# running sessions
# --------------------------------------------------------------------------
def active_tui_sessions() -> list[dict]:
    rows = read_json(GROK_HOME / "active_sessions.json")
    seen, out = set(), []
    for row in rows if isinstance(rows, list) else []:
        if not isinstance(row, dict):
            continue
        sid, pid = row.get("session_id"), row.get("pid")
        if not isinstance(sid, str) or sid in seen or not pid_alive(pid) or not pid_is(pid, "grok"):
            continue
        seen.add(sid)
        out.append({"sessionId": sid, "pid": pid, "cwd": str(row.get("cwd") or ""), "kind": "tui"})
    return out


def jobs(running_only: bool = False) -> list[dict]:
    out = []
    try:
        entries = list(JOBS.iterdir())
    except OSError:
        return out
    for d in entries:
        job = read_json(d / "job.json")
        if not isinstance(job, dict):
            continue
        status = job.get("status")
        if status == "running" and not (pid_alive(job.get("runnerPid")) and pid_is(job["runnerPid"], "jobs.py")):
            status = "lost"  # runner died without writing its result (reboot, kill -9)
        elif status == "starting":
            try:
                if time.time() - (d / "job.json").stat().st_mtime > 60:
                    status = "lost"  # the runner never came up
            except OSError:
                status = "lost"
        job["status"] = status
        if running_only and status != "running":
            continue
        out.append(job)
    def order(j: dict) -> tuple:
        ns = j.get("createdNs")
        return (str(j.get("startedAt") or ""), ns if isinstance(ns, int) else 0, str(j.get("id") or ""))
    out.sort(key=order, reverse=True)
    return out


def _attention_dirs() -> list[Path]:
    dirs = [ATTENTION]
    tmp = _tmp_attention()
    if tmp:
        dirs.append(tmp)
    return dirs


def _tmp_attention() -> Path | None:
    base = Path(os.environ.get("TMPDIR") or "/tmp") / f"{MARK}-{os.getuid()}"
    return base / "attention"


def _owned_dir(path: Path) -> bool:
    try:
        st = path.lstat()
    except OSError:
        return False
    import stat as _stat
    return _stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid() and (st.st_mode & 0o077) == 0


def waiting_sessions(active_ids: set[str]) -> list[str]:
    out = []
    for d in _attention_dirs():
        if not _owned_dir(d):
            continue
        for f in d.glob("*.json"):
            sid = f.stem
            if sid in active_ids:
                out.append(sid)
            else:
                try:  # stale: the session closed or crashed while waiting
                    if time.time() - f.stat().st_mtime > 300:
                        f.unlink()
                except OSError:
                    pass
    return sorted(set(out))


def hooks_installed() -> bool:
    return (GROK_HOME / "hooks" / f"{MARK}.json").exists()


# --------------------------------------------------------------------------
# today's tokens
# --------------------------------------------------------------------------
def _turn_tokens(turn: dict) -> int:
    """Same arithmetic as Omarchy's own Grok collector: uncached + cached input,
    output and cache writes, per model; the turn's own totals when it has no models."""
    models = turn.get("modelUsage")
    total = 0
    if isinstance(models, dict) and models:
        for bucket in models.values():
            if not isinstance(bucket, dict):
                continue
            cached = count(bucket.get("cachedReadTokens"))
            uncached = max(0, count(bucket.get("inputTokens")) - cached)
            total += uncached + cached + count(bucket.get("outputTokens")) + count(bucket.get("cacheCreationTokens"))
        return total
    cached = count(turn.get("cachedReadTokens"))
    uncached = max(0, count(turn.get("inputTokens")) - cached)
    return uncached + cached + count(turn.get("outputTokens")) + count(turn.get("cacheCreationTokens"))


def tokens_today() -> int:
    today = datetime.now().astimezone().date().isoformat()
    midnight = datetime.now().astimezone().replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    cache = read_json(TOKENS_CACHE)
    if not isinstance(cache, dict) or cache.get("day") != today:
        cache = {"day": today, "files": {}}
    files_cache = cache.get("files") if isinstance(cache.get("files"), dict) else {}
    fresh: dict[str, dict] = {}
    seen: set[str] = set()
    total = 0
    for usage in (GROK_HOME / "sessions").glob("*/*/usage.json"):
        try:
            st = usage.stat()
        except OSError:
            continue
        if st.st_mtime < midnight:
            continue  # nothing in it ended today: skip without opening it
        key = str(usage)
        stamp = f"{st.st_mtime_ns}:{st.st_size}"
        entry = files_cache.get(key)
        if not (isinstance(entry, dict) and entry.get("stamp") == stamp):
            rows = []
            data = read_json(usage)
            turns = data.get("turns") if isinstance(data, dict) else None
            for turn in turns if isinstance(turns, list) else []:
                if not isinstance(turn, dict):
                    continue
                ended = parse_time(turn.get("endedAt"))
                if not ended or ended.astimezone().date().isoformat() != today:
                    continue
                ident = json.dumps([turn.get("endedAt"), turn.get("modelUsage"), turn.get("totalTokens")], sort_keys=True, default=str)
                rows.append([ident, _turn_tokens(turn)])
            entry = {"stamp": stamp, "rows": rows}
        fresh[key] = entry
        for ident, tokens in entry.get("rows", []):
            if ident in seen:
                continue  # a fork repeats its parent's turns
            seen.add(ident)
            total += count(tokens)
    try:
        STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
        tmp = TOKENS_CACHE.with_name(f".tokens-cache.{os.getpid()}.tmp")
        tmp.write_text(json.dumps({"day": today, "files": fresh}))
        os.replace(tmp, TOKENS_CACHE)
    except OSError:
        pass
    return total


def status() -> dict:
    tui = active_tui_sessions()
    running_jobs = jobs(running_only=True)
    ids = {s["sessionId"] for s in tui}
    waiting = waiting_sessions(ids)
    return {
        "running": len(tui) + len(running_jobs),
        "interactive": len(tui),
        "dispatched": len(running_jobs),
        "waiting": len(waiting),
        "waitingTracked": hooks_installed(),
        "tokensToday": tokens_today(),
        "sessions": [{"sessionId": s["sessionId"], "cwd": s["cwd"], "waiting": s["sessionId"] in waiting} for s in tui],
        "jobs": [{"id": j.get("id"), "project": j.get("project"), "mode": j.get("mode")} for j in running_jobs],
    }


# --------------------------------------------------------------------------
# sessions for the resume picker
# --------------------------------------------------------------------------
def sessions(limit: int = 20) -> list[dict]:
    summaries = []
    for path in (GROK_HOME / "sessions").glob("*/*/summary.json"):
        try:
            summaries.append((path.stat().st_mtime, path))
        except OSError:
            continue
    summaries.sort(reverse=True)
    out = []
    for _, path in summaries[: max(limit * 4, 40)]:
        data = read_json(path)
        if not isinstance(data, dict):
            continue
        kind = str(data.get("session_kind") or "")
        if kind.startswith("subagent") or data.get("hidden") is True:
            continue
        info = data.get("info") if isinstance(data.get("info"), dict) else {}
        sid = info.get("id") or path.parent.name
        cwd = info.get("cwd")
        if not isinstance(sid, str) or not SAFE_ID.match(sid) or not isinstance(cwd, str) or not cwd.startswith("/"):
            continue
        title = data.get("generated_title") or data.get("session_summary") or ""
        title = " ".join(str(title).split())[:120] or "(untitled)"
        when = parse_time(data.get("last_active_at")) or parse_time(data.get("updated_at"))
        out.append({
            "sessionId": sid,
            "title": title,
            "cwd": cwd,
            "project": Path(data.get("source_workspace_dir") or data.get("git_root_dir") or cwd).name or cwd,
            "updatedAt": when.isoformat() if when else "",
            "exists": os.path.isdir(cwd),
            "kind": kind or "session",
        })
    out.sort(key=lambda s: s["updatedAt"], reverse=True)
    return out[:limit]


def ago(iso: str) -> str:
    when = parse_time(iso)
    if not when:
        return ""
    secs = max(0, int(time.time() - when.timestamp()))
    for unit, size in (("d", 86400), ("h", 3600), ("m", 60)):
        if secs >= size:
            return f"{secs // size}{unit} ago"
    return "just now"


# --------------------------------------------------------------------------
# projects for quick dispatch
# --------------------------------------------------------------------------
def git_root(path: str) -> str | None:
    p = Path(path)
    for cand in [p, *p.parents]:
        if (cand / ".git").exists():
            return str(cand)
        if cand == HOME or cand == Path("/"):
            break
    return None


def _git_activity(root: str) -> float:
    best = 0.0
    for rel in (".git/index", ".git/HEAD", ".git/logs/HEAD", ".git"):
        try:
            best = max(best, os.stat(os.path.join(root, rel)).st_mtime)
        except OSError:
            pass
    return best


def projects(limit: int = 15, first: str | None = None) -> list[dict]:
    found: dict[str, float] = {}
    worktrees = str(GROK_HOME / "worktrees")
    for s in sessions(limit=80):
        for cand in (s["cwd"],):
            if cand.startswith(worktrees):
                continue
            root = git_root(cand) if os.path.isdir(cand) else None
            if root:
                t = parse_time(s["updatedAt"])
                found[root] = max(found.get(root, 0.0), t.timestamp() if t else 0.0)
    dirs = config().get("project_dirs") or "~/Code:~/code:~/Projects:~/projects:~/src:~/Work:~/work:~/dev:~/git:~/repos:~/Development"
    for base in dirs.split(":"):
        base_p = Path(os.path.expanduser(base.strip())) if base.strip() else None
        if not base_p or not base_p.is_dir():
            continue
        for depth_glob in ("*/.git", "*/*/.git"):
            for g in base_p.glob(depth_glob):
                root = str(g.parent)
                found[root] = max(found.get(root, 0.0), _git_activity(root))
    ordered = sorted(found.items(), key=lambda kv: kv[1], reverse=True)
    out = []
    if first:
        root = git_root(first) or (first if os.path.isdir(first) else None)
        if root:
            out.append({"path": root, "name": Path(root).name or root, "focused": True})
    for root, when in ordered:
        if any(o["path"] == root for o in out):
            continue
        out.append({"path": root, "name": Path(root).name, "focused": False,
                    "ago": ago(datetime.fromtimestamp(when, timezone.utc).isoformat()) if when else ""})
        if len(out) >= limit:
            break
    return out


# --------------------------------------------------------------------------
# focused terminal cwd (same rules as Omarchy's omarchy-cmd-terminal-cwd, but
# it says "nothing" instead of falling back to $HOME, so the caller decides)
# --------------------------------------------------------------------------
def focused_cwd() -> str | None:
    try:
        raw = subprocess.run(["hyprctl", "activewindow", "-j"], capture_output=True, text=True, timeout=2).stdout
        win = json.loads(raw or "{}")
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    pid = win.get("pid") if isinstance(win, dict) else None
    if not isinstance(pid, int) or pid <= 0:
        return None
    shell_pid = 0
    for children in Path(f"/proc/{pid}/task").glob("*/children"):
        try:
            for child in children.read_text().split():
                shell_pid = max(shell_pid, int(child))
        except (OSError, ValueError):
            continue
    if not shell_pid:
        return None
    try:
        stat = Path(f"/proc/{shell_pid}/stat").read_text()
        fields = stat.rsplit(")", 1)[1].split()
        session, tty_nr = int(fields[3]), int(fields[4])
    except (OSError, ValueError, IndexError):
        return None
    if session != shell_pid or tty_nr == 0:
        return None  # not a terminal's own shell (e.g. a browser helper)
    try:
        exe = os.path.realpath(f"/proc/{shell_pid}/exe")
        shells = {os.path.realpath(line.strip()) for line in Path("/etc/shells").read_text().splitlines()
                  if line.strip().startswith("/")}
    except OSError:
        return None
    if exe not in shells:
        return None
    cwd = os.path.realpath(f"/proc/{shell_pid}/cwd")
    return cwd if os.path.isdir(cwd) else None


# --------------------------------------------------------------------------
# Grok hook: track "waiting for your input" per session (opt-in)
# --------------------------------------------------------------------------
WAIT = {"permission_prompt", "elicitation_dialog"}
CLEAR_EVENTS = {"user_prompt_submit", "post_tool_use", "post_tool_use_failure", "permission_denied",
                "stop", "stop_failure", "stop_cancelled", "session_end"}


def _snake(name: str) -> str:
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


def hook() -> int:
    try:
        event = json.loads(sys.stdin.read(1024 * 1024) or "{}")
    except ValueError:
        return 0
    if not isinstance(event, dict) or event.get("subagentType"):
        return 0  # a subagent's events are not the session's
    sid = event.get("sessionId") or event.get("session_id")
    if not isinstance(sid, str) or not SAFE_ID.match(sid):
        return 0
    name = event.get("hookEventName")
    name = name if isinstance(name, str) and name.islower() else _snake(str(event.get("hook_event_name") or ""))
    ntype = event.get("notificationType") or event.get("notification_type")
    if name == "notification" and ntype in WAIT:
        waiting = True
    elif name in CLEAR_EVENTS or (name == "notification" and ntype == "idle_prompt"):
        waiting = False
    else:
        return 0
    for d in (ATTENTION, _tmp_attention()):
        if d is None:
            continue
        try:
            if waiting:
                d.mkdir(parents=True, exist_ok=True, mode=0o700)
                if not _owned_dir(d):
                    continue
                tmp = d / f".{sid}.{os.getpid()}"
                tmp.write_text(json.dumps({"sessionId": sid, "since": int(time.time()), "type": ntype}))
                os.replace(tmp, d / f"{sid}.json")
                return 0  # one place is enough
            (d / f"{sid}.json").unlink(missing_ok=True)
        except OSError:
            continue  # sandboxed session: try the next place
    return 0


# --------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="agents")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("status")
    s.add_argument("--json", action="store_true")
    ss = sub.add_parser("sessions")
    ss.add_argument("--limit", type=int, default=20)
    p = sub.add_parser("projects")
    p.add_argument("--limit", type=int, default=15)
    p.add_argument("--first")
    sub.add_parser("focused-cwd")
    sub.add_parser("hook")
    args = ap.parse_args(argv)
    if args.cmd == "hook":
        try:
            return hook()
        except Exception:  # a hook must never get in Grok's way
            return 0
    if args.cmd == "status":
        data = status()
        if args.json:
            print(json.dumps(data))
        else:
            print(f"running {data['running']} (interactive {data['interactive']}, dispatched {data['dispatched']}), "
                  f"waiting {data['waiting']}{'' if data['waitingTracked'] else ' (not tracked: run integrate hooks)'}, "
                  f"tokens today {data['tokensToday']}")
    elif args.cmd == "sessions":
        for row in sessions(args.limit):
            row["ago"] = ago(row["updatedAt"])
            print(json.dumps(row))
    elif args.cmd == "projects":
        for row in projects(args.limit, args.first):
            print(json.dumps(row))
    elif args.cmd == "focused-cwd":
        cwd = focused_cwd()
        if not cwd:
            return 1
        print(cwd)
    return 0


if __name__ == "__main__":
    sys.exit(main())
