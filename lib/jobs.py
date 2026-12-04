#!/usr/bin/env python3
"""Quick dispatch: run Grok Build headless on a project in the background.

  jobs.py start --dir DIR --mode MODE --task-file FILE --grok GROK --launcher LAUNCHER
  jobs.py run JOB_DIR          (the detached runner; started by `start`)
  jobs.py list [--limit N]     recent jobs, newest first (JSON lines)
  jobs.py show JOB_ID          one job as JSON
  jobs.py cancel JOB_ID        stop a running job (SIGINT, as Ctrl+C would)

Each job lives in ~/.local/state/omarchy-grok-build/jobs/<id>/ (mode 0700):
job.json, prompt.txt, result.json (Grok's --output-format json, at most 4 MiB),
result.md, stderr.log (at most 256 KiB, the tail). The run is its own process
group. After grok exits, or when the time limit is up, waiting for the output
pipes is bounded, and a child that still holds them is stopped with the group.
The task is then recorded as done, failed, or timed out. Nothing is sent
anywhere except by Grok itself.

Permission modes (Grok's own, verified in its source and bundled docs: in a
headless run "a tool call that needs approval is refused unless you pass
--always-approve"):

  read      --permission-mode default     read-only tools and Grok's built-in
                                          read-only shell commands; edits and other
                                          commands are refused.            (default)
  worktree  --permission-mode acceptEdits --worktree=<name> --sandbox workspace
                                          edits allowed, but only in a fresh git
                                          worktree under ~/.grok/worktrees; other
                                          commands are refused.
  auto      --permission-mode auto --worktree=<name> --sandbox workspace
                                          Grok's Auto mode (a safety-check classifier)
                                          decides what may run, in a fresh worktree.
                                          Tools the check escalates are refused
                                          (a headless run cannot ask). Verified:
                                          --permission-mode auto is a real flag and
                                          is wired in headless via default_auto_mode;
                                          the classifier is on unless [auto_mode]
                                          enabled = false. Never --always-approve.
  auto-edit --permission-mode auto --sandbox workspace
                                          Auto, but edits stay in the project.
  edit      --permission-mode acceptEdits --sandbox workspace
                                          edits allowed in the project itself;
                                          other commands are refused.

--always-approve / bypassPermissions is never used. A tool that still needs
approval ends the run with exit 0; we label that "needs-approval", not failed.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import secrets
import select
import shutil
import signal
import subprocess
import sys
import threading
import time
import uuid
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import agents  # noqa: E402

MODES = {
    "read": {"label": "Read-only", "permission": "default", "sandbox": None, "worktree": False},
    "worktree": {"label": "Edit in a new worktree", "permission": "acceptEdits", "sandbox": "workspace", "worktree": True},
    "auto": {"label": "Auto in a new worktree", "permission": "auto", "sandbox": "workspace", "worktree": True},
    "auto-edit": {"label": "Auto in place", "permission": "auto", "sandbox": "workspace", "worktree": False},
    "edit": {"label": "Edit in place", "permission": "acceptEdits", "sandbox": "workspace", "worktree": False},
}
GLYPH = "\U000f06a9"  # nf-md-robot, as on the bar
JOB_ID = re.compile(r"^\d{8}-\d{6}-[0-9a-f]{6}$")
MAX_TASK = 32 * 1024
# Retained job output. stdout keeps a prefix (the headless result is one JSON
# document). stderr keeps a tail, which is what a failure diagnosis needs.
# agents.read_json refuses anything larger than 4 MiB, so the stdout cap matches.
MAX_STDOUT_BYTES = 4 * 1024 * 1024
MAX_STDERR_BYTES = 256 * 1024
TAIL_BYTES = 8 * 1024
# How long the output readers may block after grok itself has exited. A
# grandchild that inherited the pipes must not keep the job marked running.
CAPTURE_SHUTDOWN_SECONDS = 3
CAPTURE_POLL_SECONDS = 0.2
# Grok writes its result and exits on SIGINT. Give it that long, then stop
# the whole process group. The wait after SIGKILL is bounded too.
SIGINT_GRACE_SECONDS = 30
LEADER_KILL_WAIT_SECONDS = 5


def _write_json(path: Path, data: dict) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2)
    os.replace(tmp, path)


def job_dir(job_id: str) -> Path:
    if not JOB_ID.match(job_id or ""):
        raise SystemExit(f"invalid job id: {job_id!r}")
    return agents.JOBS / job_id


def load(job_id: str) -> dict:
    data = agents.read_json(job_dir(job_id) / "job.json")
    if not isinstance(data, dict):
        raise SystemExit(f"no such job: {job_id}")
    return data


# --------------------------------------------------------------------------
def build_command(job: dict, cfg: dict) -> list[str]:
    mode = MODES[job["mode"]]
    cmd = [job["grok"], "--no-auto-update",
           "--prompt-file", str(job_dir(job["id"]) / "prompt.txt"),
           "--output-format", "json",
           "--cwd", job["dir"],
           "--session-id", job["sessionId"],
           "--permission-mode", mode["permission"]]
    sandbox = cfg.get("dispatch_sandbox", "auto").strip() or "auto"
    if sandbox == "auto":
        sandbox = mode["sandbox"]
    elif sandbox in ("off", "none", "no"):
        sandbox = None
    if sandbox:
        if not re.match(r"^[A-Za-z0-9_-]{1,64}$", sandbox):
            raise SystemExit(f"invalid dispatch_sandbox: {sandbox!r}")
        cmd += ["--sandbox", sandbox]
    if mode["worktree"]:
        cmd.append(f"--worktree={job['worktree']}")
    model = cfg.get("dispatch_model", "").strip()
    if model:
        if not re.match(r"^[A-Za-z0-9._:/-]{1,100}$", model):
            raise SystemExit(f"invalid dispatch_model: {model!r}")
        cmd += ["--model", model]
    turns = cfg.get("dispatch_max_turns", "").strip()
    if turns.isdigit() and int(turns) > 0:
        cmd += ["--max-turns", turns]
    return cmd


def start(args) -> int:
    d = os.path.realpath(args.dir)
    if not os.path.isdir(d):
        raise SystemExit(f"not a folder: {args.dir}")
    if args.mode not in MODES:
        raise SystemExit(f"unknown mode {args.mode!r} (read, worktree, auto, auto-edit, edit)")
    task = Path(args.task_file).read_text() if args.task_file != "-" else sys.stdin.read()
    task = task.strip()
    if not task:
        raise SystemExit("empty task")
    if len(task) > MAX_TASK:
        raise SystemExit("task is too long")
    if MODES[args.mode]["worktree"] and not agents.git_root(d):
        raise SystemExit(f"{d} is not in a git repository; pick 'auto-edit', 'read' or 'edit'")
    grok = os.path.realpath(args.grok)
    if not os.access(grok, os.X_OK):
        raise SystemExit(f"grok not executable: {args.grok}")
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    job_id = f"{stamp}-{secrets.token_hex(3)}"
    jd = agents.JOBS / job_id
    agents.STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    agents.JOBS.mkdir(exist_ok=True, mode=0o700)
    jd.mkdir(mode=0o700)
    fd = os.open(jd / "prompt.txt", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as fh:
        fh.write(task + "\n")
    job = {
        "id": job_id,
        "sessionId": str(uuid.uuid4()),
        "dir": d,
        "project": Path(agents.git_root(d) or d).name or d,
        "mode": args.mode,
        "task": task[:300],
        "grok": grok,
        "launcher": os.path.realpath(args.launcher),
        "worktree": f"omarchy-{job_id[-6:]}" if MODES[args.mode]["worktree"] else None,
        "status": "starting",
        "startedAt": datetime.now().astimezone().isoformat(timespec="seconds"),
        "createdNs": time.time_ns(),  # orders jobs started within the same second
    }
    _write_json(jd / "job.json", job)
    log = os.open(jd / "runner.log", os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    subprocess.Popen([sys.executable, os.path.abspath(__file__), "run", str(jd)],
                            stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                            start_new_session=True, close_fds=True, cwd=d)
    os.close(log)
    # The runner records its own PID and status; writing job.json here too would race it.
    print(json.dumps({"id": job_id, "sessionId": job["sessionId"], "project": job["project"], "mode": args.mode}))
    return 0


# --------------------------------------------------------------------------
def notify(job: dict, headline: str, body: str, urgency: str) -> None:
    body = " ".join(body.split())
    if len(body) > 240:
        body = body[:237] + "..."
    launcher = job["launcher"]
    base = ["--app-name", "Grok Build", "-g", GLYPH, "-u", urgency, headline, body]
    attempts = []
    if shutil.which("omarchy-notification-send"):
        attempts.append(["omarchy-notification-send", *base,
                         "--action", "Open session", launcher, "job-open",
                         "--action", "Show result", launcher, "job-result",
                         "--with", job["id"]])
        attempts.append(["omarchy-notification-send", *base, "--exec", launcher, "job-open", job["id"]])
        attempts.append(["omarchy-notification-send", headline, body])
    if shutil.which("notify-send"):
        attempts.append(["notify-send", "-a", "Grok Build", "-u", urgency, "--", headline, body])
    for cmd in attempts:
        try:
            if subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=15).returncode == 0:
                return
        except (OSError, subprocess.SubprocessError):
            continue


def _write_limited(path: Path, data: bytes) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as fh:
        fh.write(data)


def _read_chunk(fd: int, stop: threading.Event):
    """One pipe read. b'' is EOF. None means `stop` was set before another byte."""
    while not stop.is_set():
        try:
            ready, _, _ = select.select([fd], [], [], CAPTURE_POLL_SECONDS)
        except (ValueError, OSError):
            return b""
        if not ready:
            continue
        try:
            return os.read(fd, 1 << 16)
        except BlockingIOError:
            continue
        except OSError:
            return b""
    return None


def _drain_prefix(src, dest: Path, limit: int, stop: threading.Event) -> bool:
    """Copy src to dest, keeping at most `limit` bytes. Further bytes are discarded.

    Returns True when output was truncated. Reads are polled so `stop` bounds
    the wait when a descendant still holds the write end. While the run is
    going, the pipe is still drained, so the child does not block on a full pipe.
    """
    kept = 0
    truncated = False
    raw = src.fileno()
    fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as fh:
        while True:
            chunk = _read_chunk(raw, stop)
            if not chunk:
                break
            if kept >= limit:
                truncated = True
                continue
            room = limit - kept
            if len(chunk) > room:
                fh.write(chunk[:room])
                kept = limit
                truncated = True
            else:
                fh.write(chunk)
                kept += len(chunk)
    return truncated


def _drain_tail(src, dest: Path, limit: int, stop: threading.Event) -> bool:
    """Keep only the last `limit` bytes of src and write them to dest."""
    buf = bytearray()
    truncated = False
    raw = src.fileno()
    while True:
        chunk = _read_chunk(raw, stop)
        if not chunk:
            break
        if len(buf) + len(chunk) > limit:
            truncated = True
        buf.extend(chunk)
        if len(buf) > limit:
            del buf[: len(buf) - limit]
    _write_limited(dest, bytes(buf))
    return truncated


def _signal_group(pgid: int, sig: int) -> None:
    """Signal the grok process group. The runner is in a different session.

    killpg(0) would hit the caller's own group, so a non-positive id is ignored.
    A missing group is ignored too: falling back to kill(pid) could hit a recycled pid.
    """
    if isinstance(pgid, bool) or not isinstance(pgid, int) or pgid <= 1:
        return
    try:
        os.killpg(pgid, sig)
    except OSError:
        pass


def _interrupt(pid: int) -> None:
    """SIGINT the group when pid leads it (the run we started), else just that process."""
    try:
        pgid = os.getpgid(pid)
    except OSError:
        return
    if pgid == pid:
        _signal_group(pgid, signal.SIGINT)
        return
    try:
        os.kill(pid, signal.SIGINT)
    except OSError:
        pass


def _join_threads(threads: list[threading.Thread], timeout: float) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if all(not thread.is_alive() for thread in threads):
            return True
        slice_s = min(0.05, max(0.0, deadline - time.monotonic()))
        for thread in threads:
            thread.join(slice_s)
    return all(not thread.is_alive() for thread in threads)


def _finish_capture(pgid: int, stop: threading.Event, threads: list[threading.Thread]) -> None:
    """Stop waiting for pipes. Bound the wait, then stop descendants still in the group."""
    if _join_threads(threads, CAPTURE_SHUTDOWN_SECONDS):
        stop.set()
        return
    _signal_group(pgid, signal.SIGKILL)
    stop.set()
    _join_threads(threads, CAPTURE_SHUTDOWN_SECONDS)


def _read_tail(path: Path, max_bytes: int) -> str:
    """The last max_bytes of path, decoded. Does not read the rest of the file."""
    try:
        with open(path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            size = fh.tell()
            fh.seek(max(0, size - max_bytes))
            data = fh.read(max_bytes)
    except OSError:
        return ""
    text = data.decode("utf-8", "replace")
    if size > max_bytes:
        newline = text.find("\n")
        if newline != -1:
            text = text[newline + 1:]
    return text


def _tail(path: Path, lines: int = 6) -> str:
    text = _read_tail(path, TAIL_BYTES)
    keep = [ln for ln in text.strip().splitlines() if ln.strip()][-lines:]
    return "\n".join(keep)



# Grok's headless docs (1.0.98 user-guide/14-headless-mode.md): a tool that needs
# approval is refused, stderr names it once as
#   "permission required: <call> was not run, as a headless run cannot ask for approval"
# and the exit code stays 0. That is a stop, not a crash.
PERM_RE = re.compile(
    r"permission required:\s*(.+?)(?:\s+was not run|, as a headless run|\s*$)",
    re.IGNORECASE | re.DOTALL,
)


def permission_needed(*parts) -> str | None:
    chunks = []
    for p in parts:
        if isinstance(p, Path):
            chunks.append(_read_tail(p, TAIL_BYTES))
        elif p:
            chunks.append(str(p))
    blob = "\n".join(chunks)
    m = PERM_RE.search(blob)
    if m:
        return re.sub(r"\s+", " ", m.group(1)).strip(" .")[:160] or "a tool"
    if re.search(r"headless run cannot ask|permission required:", blob, re.I):
        return "a tool"
    return None


def _give_up(jd: Path, job: dict, why: str) -> int:
    job.update({"status": "failed", "error": why, "exitCode": None,
                "finishedAt": datetime.now().astimezone().isoformat(timespec="seconds")})
    _write_json(jd / "job.json", job)
    fd = os.open(jd / "result.md", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(f"# Grok task did not run\n\n{why}\n\nFix it in ~/.config/omarchy-grok-build/config and dispatch again.\n")
    notify(job, f"Grok task failed: {job.get('project', '')}", why, "critical")
    return 1


def run(jd: Path) -> int:
    job = agents.read_json(jd / "job.json")
    if not isinstance(job, dict):
        return 1
    cfg = agents.config()
    try:
        minutes = max(1, min(24 * 60, int(cfg.get("dispatch_timeout_minutes", "60"))))
    except ValueError:
        minutes = 60
    seconds = minutes * 60
    override = os.environ.get("OMARCHY_GROK_BUILD_TIMEOUT_SECONDS", "")
    if override.isdigit() and int(override) > 0:  # for the test-suite
        seconds = int(override)
    try:
        cmd = build_command(job, cfg)
    except SystemExit as exc:  # a bad config value: say so instead of hanging in "starting"
        return _give_up(jd, job, str(exc))
    job["command"] = cmd
    job["runnerPid"] = os.getpid()
    job["status"] = "running"
    _write_json(jd / "job.json", job)
    env = dict(os.environ)
    env.pop("NO_COLOR", None)
    started = time.time()
    timed_out = False
    rc = None
    try:
        proc = subprocess.Popen(
            cmd, cwd=job["dir"], stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
            start_new_session=True,  # own process group, so a child can be stopped with it
        )
    except OSError as exc:
        return _give_up(jd, job, f"could not start grok: {exc.strerror or exc}")
    pgid = proc.pid
    capture = {"stdout": False, "stderr": False}
    stop = threading.Event()

    def _capture_stdout() -> None:
        try:
            capture["stdout"] = _drain_prefix(proc.stdout, jd / "result.json", MAX_STDOUT_BYTES, stop)
        finally:
            if proc.stdout:
                proc.stdout.close()

    def _capture_stderr() -> None:
        try:
            capture["stderr"] = _drain_tail(proc.stderr, jd / "stderr.log", MAX_STDERR_BYTES, stop)
        finally:
            if proc.stderr:
                proc.stderr.close()

    t_out = threading.Thread(target=_capture_stdout, name="job-stdout", daemon=True)
    t_err = threading.Thread(target=_capture_stderr, name="job-stderr", daemon=True)
    threads = [t_out, t_err]
    t_out.start()
    t_err.start()
    job["grokPid"] = proc.pid
    _write_json(jd / "job.json", job)
    try:
        try:
            rc = proc.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            timed_out = True
            _signal_group(pgid, signal.SIGINT)  # the group, as Ctrl+C would; Grok flushes and exits
            try:
                rc = proc.wait(timeout=SIGINT_GRACE_SECONDS)
            except subprocess.TimeoutExpired:
                _signal_group(pgid, signal.SIGKILL)
                try:
                    rc = proc.wait(timeout=LEADER_KILL_WAIT_SECONDS)
                except subprocess.TimeoutExpired:
                    rc = None
    finally:
        # Readers block until every holder of the pipe closes it. A grandchild
        # that inherited stdout/stderr would make an unbounded join() sit here
        # forever, and the job would stay "running" past the deadline.
        _finish_capture(pgid, stop, threads)
    if capture["stdout"] or capture["stderr"]:
        job["outputTruncated"] = True
    result = agents.read_json(jd / "result.json")
    result = result if isinstance(result, dict) else {}
    text = str(result.get("text") or result.get("result") or "").strip()
    error = str(result.get("message") or result.get("error") or "") or _tail(jd / "stderr.log")
    needed = permission_needed(text, error, jd / "stderr.log")
    is_error = rc != 0 or result.get("is_error") is True or result.get("type") == "error"
    if timed_out:
        status = "timeout"
    elif needed:
        status = "needs-approval"  # exit is 0; do not call this a failure
    elif is_error:
        status = "failed"
    else:
        status = "done"
    usage = result.get("usage") if isinstance(result.get("usage"), dict) else {}
    job.update({
        "status": status,
        "exitCode": rc,
        "finishedAt": datetime.now().astimezone().isoformat(timespec="seconds"),
        "durationSeconds": int(time.time() - started),
        "stopReason": result.get("stopReason") or ("permission_required" if needed else None),
        "neededApproval": needed,
        "resultCwd": result.get("cwd") if isinstance(result.get("cwd"), str) else None,
        "tokens": agents.count(usage.get("total_tokens")),
    })
    if isinstance(result.get("sessionId"), str) and agents.SAFE_ID.match(result["sessionId"]):
        job["sessionId"] = result["sessionId"]
    # Record the terminal state before the longer result write, so a failure
    # there cannot leave the job marked running after the deadline.
    _write_json(jd / "job.json", job)
    if status == "needs-approval":
        status_line = f"Stopped: needed approval for {needed} (exit {rc}, {job['durationSeconds']}s)"
        hint = (
            f"A headless run cannot ask, so that call was not run.\n\n"
            f"Open the session (`grok --resume {job['sessionId']}`) to continue and approve it."
        )
        if not str(job.get("mode") or "").startswith("auto"):
            hint += " Or dispatch again and pick Auto: Grok's safety check decides what may run (this plugin never uses --always-approve)."
        else:
            hint += " Auto already allowed the calls the safety check approved; this one was escalated."
    else:
        status_line = f"{status} (exit {rc}, {job['durationSeconds']}s)"
        hint = ""
    md = [f"# Grok Build: {job['project']}", "",
          f"- Task: {job['task']}",
          f"- Folder: {job.get('resultCwd') or job['dir']}",
          f"- Mode: {MODES.get(job['mode'], {}).get('label') or job['mode']}",
          f"- Session: {job['sessionId']}  (resume: grok --resume {job['sessionId']})",
          f"- Status: {status_line}", ""]
    if hint:
        md += [hint, ""]
    md += [text] if text else (["(no answer)", "", "```", error, "```"] if error else ["(no answer)"])
    fd = os.open(jd / "result.md", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        fh.write("\n".join(md) + "\n")
    if status == "done":
        notify(job, f"Grok finished: {job['project']}", text or "Done.", "normal")
    elif status == "timeout":
        notify(job, f"Grok timed out: {job['project']}", f"Stopped after {seconds // 60 or 1} min. {text}", "normal")
    elif status == "needs-approval":
        notify(job, f"Grok stopped: {job['project']}",
               f"Needed approval for {needed}. Open the session to approve it"
               + ("" if str(job.get("mode") or "").startswith("auto") else ", or dispatch again with Auto")
               + ".", "normal")
    else:
        notify(job, f"Grok task failed: {job['project']}", error or f"exit code {rc}", "critical")
    return 0


# --------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="jobs")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("start")
    s.add_argument("--dir", required=True)
    s.add_argument("--mode", default="read")
    s.add_argument("--task-file", required=True)
    s.add_argument("--grok", required=True)
    s.add_argument("--launcher", required=True)
    r = sub.add_parser("run")
    r.add_argument("job_dir")
    ls = sub.add_parser("list")
    ls.add_argument("--limit", type=int, default=20)
    sh = sub.add_parser("show")
    sh.add_argument("job_id")
    c = sub.add_parser("cancel")
    c.add_argument("job_id")
    args = ap.parse_args(argv)
    if args.cmd == "start":
        return start(args)
    if args.cmd == "run":
        jd = Path(args.job_dir).resolve()
        if jd.parent != agents.JOBS.resolve():
            raise SystemExit("not a job folder")
        return run(jd)
    if args.cmd == "list":
        for job in agents.jobs()[: args.limit]:
            print(json.dumps(job))
        return 0
    if args.cmd == "show":
        job = load(args.job_id)
        job["status"] = next((j["status"] for j in agents.jobs() if j.get("id") == args.job_id), job.get("status"))
        print(json.dumps(job))
        return 0
    if args.cmd == "cancel":
        job = load(args.job_id)
        pid = job.get("grokPid")
        if job.get("status") == "running" and agents.pid_alive(pid) and agents.pid_is(pid, "grok"):
            _interrupt(pid)
            print("cancelling")
            return 0
        print("not running")
        return 1
    return 2


if __name__ == "__main__":
    sys.exit(main())
