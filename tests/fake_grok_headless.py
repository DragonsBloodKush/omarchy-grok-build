#!/usr/bin/env python3
"""Stand-in for `grok` in dispatch/resume tests. Speaks just enough of the headless
interface (as documented in Grok's bundled docs/user-guide/14-headless-mode.md):
--prompt-file, --output-format json, --session-id, --cwd, --worktree=NAME, and
writes summary.json + usage.json the way Grok lays them out. Records argv to
$FAKE_GROK_LOG. The prompt steers it: FAIL -> error, SLEEP n -> wait n seconds."""
import json, os, signal, sys, time, urllib.parse
from datetime import datetime, timezone

args = sys.argv[1:]
if args[:1] in (["--version"], ["-v"]):
    print("grok 9.9.9 (fake)")
    sys.exit(0)
with open(os.environ.get("FAKE_GROK_LOG", "/dev/null"), "a") as log:
    log.write(json.dumps({"argv": args, "cwd": os.getcwd()}) + "\n")

def opt(name):
    for i, a in enumerate(args):
        if a == name and i + 1 < len(args):
            return args[i + 1]
        if a.startswith(name + "="):
            return a.split("=", 1)[1]
    return None

if args[:1] == ["dashboard"]:  # the agents view; STUB_NO_DASHBOARD=1 plays a grok without it
    sys.exit(2 if os.environ.get("STUB_NO_DASHBOARD") == "1" else 0)
if "--resume" in args or "-r" in args:
    sys.exit(0)  # interactive resume: nothing to emulate
prompt = open(opt("--prompt-file")).read() if opt("--prompt-file") else ""
sid = opt("--session-id") or "00000000-0000-4000-8000-000000000000"
cwd = opt("--cwd") or os.getcwd()
wt = opt("--worktree")
home = os.environ.get("GROK_HOME") or os.path.join(os.environ["HOME"], ".grok")
if wt:
    cwd = os.path.join(home, "worktrees", os.path.basename(cwd), wt)
    os.makedirs(cwd, exist_ok=True)

def result(stop="end_turn", text="All good: 3 files read.", err=False):
    now = datetime.now(timezone.utc).isoformat()
    d = os.path.join(home, "sessions", urllib.parse.quote(cwd, safe=""), sid)
    os.makedirs(d, exist_ok=True)
    json.dump({"info": {"id": sid, "cwd": cwd}, "session_summary": prompt.strip()[:40], "generated_title": "Fake: " + prompt.strip()[:30],
               "created_at": now, "updated_at": now, "last_active_at": now, "num_messages": 2, "current_model_id": "grok-fake",
               **({"session_kind": "worktree"} if wt else {})}, open(os.path.join(d, "summary.json"), "w"))
    json.dump({"sessionId": sid, "updatedAt": now, "session": {"totalTokens": 1500},
               "turns": [{"turnNumber": 1, "endedAt": now, "inputTokens": 1000, "outputTokens": 500, "totalTokens": 1500}]},
              open(os.path.join(d, "usage.json"), "w"))
    out = {"type": "result", "subtype": "error" if err else "success", "is_error": err, "text": text, "result": text,
           "stopReason": stop, "sessionId": sid, "session_id": sid, "cwd": cwd, "usage": {"total_tokens": 1500}}
    print(json.dumps(out))

def on_int(*_):
    result(stop="cancelled", text="partial answer", err=True)
    sys.exit(130)
signal.signal(signal.SIGINT, on_int)

if "HUGE" in prompt:
    # More than the job output caps: stdout prefix is kept, stderr only the tail.
    out = sys.stdout.buffer
    err = sys.stderr.buffer
    meg = b"H" * (1024 * 1024)
    for _ in range(6):
        out.write(meg)
    out.flush()
    err.write(b"HEAD-MARKER\n")
    for _ in range(3):
        err.write(b"S" * (1024 * 1024))
    err.write(b"\nTAIL-MARKER unique-failure-tail\n")
    err.flush()
    sys.exit(1)
if "FAIL" in prompt:
    print(json.dumps({"type": "error", "message": "Couldn't start session: simulated failure"}))
    print("Error: simulated failure", file=sys.stderr)
    sys.exit(1)
if "PERMISSION" in prompt:
    # Grok 1.0.98 headless: exit 0, is_error true, this line once on stderr.
    print("permission required: Execute whoami was not run, as a headless run cannot ask for approval", file=sys.stderr)
    result(stop="end_turn", text="I tried to inspect the environment.", err=True)
    sys.exit(0)
if "SLEEP" in prompt:
    n = int(prompt.split("SLEEP", 1)[1].split()[0])
    for _ in range(n * 10):
        time.sleep(0.1)
result()
