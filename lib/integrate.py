#!/usr/bin/env python3
"""Add or remove this plugin's Omarchy menu entries and Hyprland keybinding.

Everything it writes sits between two marker lines, so removing it again is exact
and never touches anything else in the file:

    // >>> omarchy-grok-build >>>     (menu, JSONC)      -- >>> omarchy-grok-build >>>  (Lua)
    ...
    // <<< omarchy-grok-build <<<

Files edited (only on explicit request):
    ~/.config/omarchy/extensions/omarchy-menu.jsonc   Omarchy menu extension file
    ~/.config/hypr/bindings.lua                       personal Hyprland bindings
    ~/.grok/hooks/omarchy-grok-build.json             (hooks only) a file of our own,
                                                      deleted again on removal

A copy of each file is kept in ~/.local/state/omarchy-grok-build/backups/ before
the first change. Symlinked files (dotfile managers) are edited in place through
the link. Standard library only.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
from pathlib import Path

MARK = "omarchy-grok-build"
DEFAULT_KEYS = "SUPER + SHIFT + K"
DEFAULT_DISPATCH_KEYS = "SUPER + ALT + SHIFT + K"
DEFAULT_RESUME_KEYS = "SUPER + CTRL + SHIFT + K"
# (subcommand, description shown in Omarchy's keybinding list)
BIND_ACTIONS = {
    "open": "Grok Build",
    "dispatch": "Grok Build: dispatch a task",
    "resume": "Grok Build: resume a session",
}
ICON = "\ue904"  # Omarchy's own Grok glyph, drawn with the "omarchy" icon font

HOME = Path(os.environ.get("HOME") or Path.home())
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config")
STATE = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local" / "state") / MARK
OMARCHY_PATH = Path(os.environ.get("OMARCHY_PATH") or "/usr/share/omarchy")
MENU_FILE = CONFIG / "omarchy" / "extensions" / "omarchy-menu.jsonc"
BIND_FILE = CONFIG / "hypr" / "bindings.lua"
PLUGIN_DIR = Path(__file__).resolve().parent.parent
LAUNCHER = PLUGIN_DIR / "bin" / "omarchy-grok-build"


class IntegrateError(Exception):
    pass


def say(msg: str = "") -> None:
    print(msg, file=sys.stderr, flush=True)


# --------------------------------------------------------------------------
# File helpers
# --------------------------------------------------------------------------
def _real(path: Path) -> Path:
    """Follow symlinks so a stowed dotfile is edited where it lives, and the link survives."""
    return Path(os.path.realpath(path))


def _read(path: Path) -> str | None:
    try:
        return _real(path).read_text()
    except FileNotFoundError:
        return None


def _backup(path: Path, text: str) -> None:
    STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    dest = STATE / "backups"
    dest.mkdir(exist_ok=True, mode=0o700)
    if any(dest.glob(path.name + ".*")):
        return  # keep the oldest copy: that is the user's original
    (dest / f"{path.name}.{time.strftime('%Y%m%d%H%M%S')}").write_text(text)


def _write(path: Path, text: str) -> None:
    target = _real(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(f".{target.name}.{os.getpid()}.tmp")
    try:
        mode = target.stat().st_mode & 0o777
    except FileNotFoundError:
        mode = 0o644
    tmp.write_text(text)
    os.chmod(tmp, mode)
    os.replace(tmp, target)


def _block_re(open_line: str, close_line: str) -> re.Pattern:
    return re.compile(
        r"^[ \t]*" + re.escape(open_line) + r"[^\n]*\n.*?^[ \t]*" + re.escape(close_line) + r"[^\n]*\n?",
        re.S | re.M,
    )


def _check_balanced(text: str, open_line: str, close_line: str, path: Path) -> None:
    o, c = text.count(open_line), text.count(close_line)
    if o != c or o > 1:
        raise IntegrateError(
            f"{path} has {o} start / {c} end markers for {MARK}; fix it by hand "
            f"(remove the lines between and including '{open_line}' and '{close_line}')."
        )


# --------------------------------------------------------------------------
# Plugin identity
# --------------------------------------------------------------------------
def plugin_id() -> str:
    try:
        return json.loads((PLUGIN_DIR / "manifest.json").read_text())["id"]
    except (OSError, ValueError, KeyError):
        raise IntegrateError("cannot read manifest.json of the plugin") from None


# --------------------------------------------------------------------------
# Menu (JSONC)
# --------------------------------------------------------------------------
M_OPEN = "// >>> " + MARK + " >>>"
M_CLOSE = "// <<< " + MARK + " <<<"


def _shq(value: str) -> str:
    return "'" + value.replace("'", "'\\''") + "'"


def menu_entries() -> dict:
    launcher = _shq(str(LAUNCHER))
    shell_json = '"${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/shell.json"'
    # `when` is evaluated by the shell on every menu open: the rows vanish while the
    # plugin is disabled or removed, with nothing left to clean up by hand.
    when = f"grep -qF {_shq(plugin_id())} {shell_json} 2>/dev/null && test -x {launcher}"
    return {
        "trigger.grok-build": {
            "icon": ICON,
            "iconFont": "omarchy",
            "label": "Grok Build",
            "description": "Open Grok Build in a terminal",
            "aliases": ["grok"],
            "when": when,
            "action": f"{launcher} open",
        },
        "trigger.grok-build-dispatch": {
            "icon": ICON,
            "iconFont": "omarchy",
            "label": "Grok Build: Dispatch",
            "description": "Open Grok's agents view in this folder, ready to start a task",
            "aliases": ["grok task", "grok dispatch"],
            "when": when,
            "action": f"{launcher} dispatch",
        },
        "trigger.grok-build-resume": {
            "icon": ICON,
            "iconFont": "omarchy",
            "label": "Grok Build: Resume",
            "description": "Reopen a recent Grok session in its project",
            "aliases": ["grok resume", "grok sessions"],
            "when": when,
            "action": f"{launcher} resume",
        },
        "update.grok-build": {
            "icon": ICON,
            "iconFont": "omarchy",
            "label": "Grok Build",
            "description": "Install or update (verified download, no root)",
            "when": when,
            "action": f"omarchy-launch-floating-terminal-with-presentation {launcher} update",
        },
    }


def _skip_ws_comments(text: str, i: int) -> int:
    n = len(text)
    while i < n:
        if text[i] in " \t\r\n":
            i += 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j + 1
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
        else:
            break
    return i


def _menu_block(rest: str) -> str:
    """The marker block. The last row only needs a comma when other rows follow."""
    more = _skip_ws_comments(rest, 0) < len(rest) and rest[_skip_ws_comments(rest, 0)] != "}"
    lines = [f"  {M_OPEN}  (managed; remove with: omarchy-grok-build unintegrate)"]
    items = list(menu_entries().items())
    for idx, (key, value) in enumerate(items):
        comma = "," if (idx < len(items) - 1 or more) else ""
        lines.append(f"  {json.dumps(key)}: {json.dumps(value, ensure_ascii=False)}{comma}")
    lines.append(f"  {M_CLOSE}")
    return "\n".join(lines) + "\n"


def menu_present() -> bool:
    text = _read(MENU_FILE)
    return bool(text and M_OPEN in text)


def menu_add() -> str:
    text = _read(MENU_FILE)
    if text is None:
        new = "{\n" + _menu_block("}") + "}\n"
        _write(MENU_FILE, new)
        _created_flag(True)
        return "created"
    _check_balanced(text, M_OPEN, M_CLOSE, MENU_FILE)
    text = _strip(text, M_OPEN, M_CLOSE)
    start = _skip_ws_comments(text, 0)
    if start >= len(text) or text[start] != "{":
        raise IntegrateError(f"{MENU_FILE} does not start with a JSON object; not touching it")
    after = start + 1
    nl = text.find("\n", after)
    split = len(text) if nl < 0 else nl + 1
    head, rest = text[:split], text[split:]
    if not head.endswith("\n"):
        head += "\n"
    _backup(MENU_FILE, text)
    _write(MENU_FILE, head + _menu_block(rest) + rest)
    return "updated"


def _strip(text: str, open_line: str, close_line: str) -> str:
    return _block_re(open_line, close_line).sub("", text, count=1)


def menu_remove() -> bool:
    text = _read(MENU_FILE)
    if text is None or M_OPEN not in text:
        return False
    _check_balanced(text, M_OPEN, M_CLOSE, MENU_FILE)
    new = _strip(text, M_OPEN, M_CLOSE)
    if _created_flag() and re.fullmatch(r"\s*\{\s*\}\s*", new):
        _real(MENU_FILE).unlink()  # we created the file and nothing else lives in it
        _created_flag(False)
    else:
        _write(MENU_FILE, new)
    return True


def _created_flag(value: bool | None = None) -> bool:
    return _note("created-menu-file", value)


# --------------------------------------------------------------------------
# Keybinding (Hyprland Lua)
# --------------------------------------------------------------------------
B_OPEN = "-- >>> " + MARK + " >>>"
B_CLOSE = "-- <<< " + MARK + " <<<"
_MODS = {"SUPER", "SHIFT", "CTRL", "ALT"}


def normalize_keys(keys: str) -> str:
    parts = [p.strip() for p in keys.split("+") if p.strip()]
    if len(parts) < 2:
        raise IntegrateError(f"'{keys}' needs at least one modifier and a key, e.g. 'SUPER + SHIFT + K'")
    alias = {"WIN": "SUPER", "MOD4": "SUPER", "CONTROL": "CTRL", "META": "ALT", "MOD1": "ALT"}
    mods, key = [], None
    for part in parts:
        up = alias.get(part.upper(), part.upper())
        if up in _MODS:
            mods.append(up)
        elif key is None:
            key = part if len(part) > 1 else part.upper()
        else:
            raise IntegrateError(f"'{keys}' has more than one non-modifier key")
    if key is None or not mods:
        raise IntegrateError(f"'{keys}' needs at least one modifier and exactly one key")
    order = ["SUPER", "CTRL", "ALT", "SHIFT"]
    mods = sorted(set(mods), key=order.index)
    return " + ".join(mods + [key])


_BIND_LITERAL = re.compile(r'"((?:[A-Za-z0-9_:]+\s*\+\s*)+[A-Za-z0-9_:]+)"')


def _canon(keys: str) -> str | None:
    try:
        return normalize_keys(keys).upper()
    except IntegrateError:
        return None


def existing_bindings() -> dict[str, str]:
    """Key combos bound by Omarchy's defaults and the user's own files -> file they are in."""
    found: dict[str, str] = {}
    files = list((OMARCHY_PATH / "default" / "hypr").rglob("*.lua"))
    files += list((CONFIG / "hypr").glob("*.lua"))
    for path in files:
        try:
            text = _real(path).read_text()
        except OSError:
            continue
        text = _strip(text, B_OPEN, B_CLOSE) if B_OPEN in text else text
        for line in text.splitlines():
            if not re.search(r"\b(?:o\.(?:bind|rebind|bind_toggle|bind_hold)|hl\.bind)\s*\(", line):
                continue
            if line.lstrip().startswith("--"):
                continue
            m = _BIND_LITERAL.search(line)
            if m:
                canon = _canon(m.group(1))
                if canon:
                    found.setdefault(canon, str(path))
    return found


def keybinding_conflict(keys: str) -> str | None:
    return existing_bindings().get(normalize_keys(keys).upper())


def bind_block(binds: dict[str, str]) -> str:
    """binds: subcommand -> key combo (normalised). One Lua block, one o.bind per action."""
    rows = []
    for action in BIND_ACTIONS:
        if binds.get(action):
            rows.append(f"    {{ {json.dumps(normalize_keys(binds[action]))}, {json.dumps(BIND_ACTIONS[action])}, {json.dumps(action)} }},")
    return "\n".join([
        f"{B_OPEN}  (managed; remove with: omarchy-grok-build unintegrate)",
        "do",
        "  -- Active only while the plugin is installed and enabled, so disabling or",
        "  -- removing it leaves nothing behind that points at a missing file.",
        '  local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")',
        f"  local launcher = {json.dumps(str(LAUNCHER))}",
        "  local binds = {",
        *rows,
        "  }",
        '  local shell_json = io.open(config .. "/omarchy/shell.json", "r")',
        "  local enabled = false",
        "  if shell_json then",
        '    enabled = shell_json:read("*a"):find(' + json.dumps(plugin_id()) + ", 1, true) ~= nil",
        "    shell_json:close()",
        "  end",
        '  local present = io.open(launcher, "r")',
        "  if present then present:close() end",
        "  if enabled and present then",
        "    for _, b in ipairs(binds) do",
        "      o.bind(b[1], b[2], \"'\" .. launcher .. \"' \" .. b[3])",
        "    end",
        "  end",
        "end",
        f"{B_CLOSE}",
    ]) + "\n"


def bind_present() -> bool:
    text = _read(BIND_FILE)
    return bool(text and B_OPEN in text)


def bound_keys() -> dict[str, str]:
    """Combos in our block, by subcommand. Reads the 0.1 single-binding format too."""
    text = _read(BIND_FILE)
    if not text or B_OPEN not in text:
        return {}
    m = _block_re(B_OPEN, B_CLOSE).search(text)
    block = m.group(0) if m else ""
    out = {}
    for keys, action in re.findall(r'\{ "([^"]+)", "[^"]*", "([a-z]+)" \}', block):
        out[action] = keys
    legacy = re.search(r'o\.bind\("([^"]+)", "Grok Build"', block)
    if legacy and "open" not in out:
        out["open"] = legacy.group(1)
    return out


def bind_keys() -> str | None:
    return bound_keys().get("open")


def bind_add(wanted: dict[str, str | None], force: bool = False,
             explicit: set[str] | None = None) -> tuple[dict[str, str], dict[str, str]]:
    """wanted: subcommand -> combo, or "" / None / "none" to leave that action unbound.
    A combo the user asked for (explicit) that is taken refuses the whole change; a
    default that is taken is skipped. Returns (bound, skipped: action -> reason)."""
    explicit = explicit or set()
    text = _read(BIND_FILE)
    if text is None:
        raise IntegrateError(
            f"{BIND_FILE} not found. This plugin targets Omarchy 4 (Hyprland Lua config); "
            "on older releases add a binding by hand."
        )
    current = {a: normalize_keys(k).upper() for a, k in bound_keys().items()}
    taken = existing_bindings()
    bound: dict[str, str] = {}
    skipped: dict[str, str] = {}
    for action in BIND_ACTIONS:
        keys = wanted.get(action)
        if not keys or keys.lower() == "none":
            continue
        keys = normalize_keys(keys)
        canon = keys.upper()
        clash = taken.get(canon)
        if clash and not force and current.get(action) != canon:
            if action in explicit:
                raise IntegrateError(f"{keys} is already bound in {clash}. Pick another combination or use --force.")
            skipped[action] = f"{keys} is already bound in {clash}"
            continue
        if canon in {k.upper() for k in bound.values()}:
            raise IntegrateError(f"{keys} is given for two actions")
        bound[action] = keys
    if not bound:
        raise IntegrateError("; ".join(skipped.values()) or "no key combination given")
    _check_balanced(text, B_OPEN, B_CLOSE, BIND_FILE)
    if B_OPEN in text:
        text = _remove_bind_block(text)  # re-adding must not grow the file
    else:
        _backup(BIND_FILE, text)
        _note("bindings-added-newline", bool(text) and not text.endswith("\n"))
    sep = ("\n" if text.endswith("\n") else "\n\n") if text else ""
    _write(BIND_FILE, text + sep + bind_block(bound))
    return bound, skipped


def _remove_bind_block(text: str) -> str:
    """Exact inverse of the add: drop the block, the blank line before it, and the newline we added."""
    new = re.sub(r"\n?" + _block_re(B_OPEN, B_CLOSE).pattern, "", text, count=1, flags=re.S | re.M)
    if _note("bindings-added-newline") and new.endswith("\n"):
        new = new[:-1]
    return new


def _note(name: str, value: bool | None = None) -> bool:
    flag = STATE / name
    if value is None:
        return flag.exists()
    if value:
        STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
        flag.write_text("1\n")
    else:
        flag.unlink(missing_ok=True)
    return value


def bind_remove() -> bool:
    text = _read(BIND_FILE)
    if text is None or B_OPEN not in text:
        return False
    _check_balanced(text, B_OPEN, B_CLOSE, BIND_FILE)
    _write(BIND_FILE, _remove_bind_block(text))
    _note("bindings-added-newline", False)
    return True


# --------------------------------------------------------------------------
# Grok hooks (optional): lets the bar count sessions waiting for your input.
# Grok keeps that state in memory only, so a Notification hook is the one way
# to see it from outside. The file is entirely ours.
# --------------------------------------------------------------------------
GROK_HOME = Path(os.environ.get("GROK_HOME") or HOME / ".grok")
HOOK_FILE = GROK_HOME / "hooks" / f"{MARK}.json"
AGENTS_PY = PLUGIN_DIR / "lib" / "agents.py"
HOOK_EVENTS = {
    "Notification": "permission_prompt|elicitation_dialog|idle_prompt",
    "UserPromptSubmit": None,
    "PostToolUse": None,
    "PostToolUseFailure": None,
    "PermissionDenied": None,
    "StopFailure": None,
    "StopCancelled": None,
    "SessionEnd": None,
}


def hook_document() -> dict:
    script = _shq(str(AGENTS_PY))
    # Fails open and silent once the plugin folder is gone.
    command = f"test -f {script} && exec python3 {script} hook || true"
    hooks: dict = {}
    for event, matcher in HOOK_EVENTS.items():
        group: dict = {"hooks": [{"type": "command", "command": command, "timeout": 5}]}
        if matcher:
            group = {"matcher": matcher, **group}
        hooks[event] = [group]
    return {"hooks": hooks}


def hooks_present() -> bool:
    return HOOK_FILE.exists()


def hooks_add() -> str:
    if not GROK_HOME.is_dir():
        raise IntegrateError(f"{GROK_HOME} not found; install and start Grok Build first")
    if HOOK_FILE.exists() and not _hook_file_is_ours():
        raise IntegrateError(f"{HOOK_FILE} exists and was not written by this plugin; not touching it")
    HOOK_FILE.parent.mkdir(parents=True, exist_ok=True, mode=0o755)
    tmp = HOOK_FILE.with_name(f".{HOOK_FILE.name}.{os.getpid()}.tmp")
    tmp.write_text(json.dumps(hook_document(), indent=2) + "\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, HOOK_FILE)
    return str(HOOK_FILE)


def _hook_file_is_ours() -> bool:
    try:
        return "agents.py" in HOOK_FILE.read_text() and MARK in HOOK_FILE.name
    except OSError:
        return False


def hooks_remove() -> bool:
    if not HOOK_FILE.exists():
        return False
    if not _hook_file_is_ours():
        raise IntegrateError(f"{HOOK_FILE} was not written by this plugin; not touching it")
    HOOK_FILE.unlink()
    return True


# --------------------------------------------------------------------------
def status() -> dict:
    return {
        "menu": menu_present(),
        "keybinding": bind_present(),
        "keys": bind_keys(),
        "bindings": bound_keys(),
        "defaultKeys": DEFAULT_KEYS,
        "defaultBindings": {"open": DEFAULT_KEYS, "dispatch": DEFAULT_DISPATCH_KEYS, "resume": DEFAULT_RESUME_KEYS},
        "hooks": hooks_present(),
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="integrate")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    a = sub.add_parser("add")
    a.add_argument("what", choices=["menu", "keybinding", "hooks", "all"])
    a.add_argument("--keys", help=f"open Grok (default: kept, else {DEFAULT_KEYS})")
    a.add_argument("--dispatch-keys", help=f"quick dispatch (default: kept, else {DEFAULT_DISPATCH_KEYS}); 'none' to skip")
    a.add_argument("--resume-keys", help=f"resume picker (default: kept, else {DEFAULT_RESUME_KEYS}); 'none' to skip")
    a.add_argument("--force", action="store_true")
    r = sub.add_parser("remove")
    r.add_argument("what", choices=["menu", "keybinding", "hooks", "all"], nargs="?", default="all")
    c = sub.add_parser("check-keys")
    c.add_argument("keys")
    args = ap.parse_args(argv)
    try:
        if args.cmd == "status":
            print(json.dumps(status()))
        elif args.cmd == "check-keys":
            clash = keybinding_conflict(args.keys)
            print(json.dumps({"keys": normalize_keys(args.keys), "free": clash is None, "boundIn": clash}))
        elif args.cmd == "add":
            if args.what in ("keybinding", "all"):
                kept = bound_keys()
                wanted = {
                    "open": args.keys or kept.get("open") or DEFAULT_KEYS,
                    "dispatch": args.dispatch_keys or kept.get("dispatch") or DEFAULT_DISPATCH_KEYS,
                    "resume": args.resume_keys or kept.get("resume") or DEFAULT_RESUME_KEYS,
                }
                explicit = {a for a, v in (("open", args.keys), ("dispatch", args.dispatch_keys),
                                           ("resume", args.resume_keys)) if v}
                bound, skipped = bind_add(wanted, args.force, explicit)
                for action, keys in bound.items():
                    say(f"Keybinding {keys}: {BIND_ACTIONS[action]}")
                for action, why in skipped.items():
                    flag = "--keys" if action == "open" else f"--{action}-keys"
                    say(f"Skipped {BIND_ACTIONS[action]}: {why} (pick another with {flag})")
                say(f"(in {BIND_FILE})")
            if args.what in ("menu", "all"):
                menu_add()
                say(f"Menu entries added to {MENU_FILE}")
            if args.what == "hooks":
                say(f"Grok hook installed: {hooks_add()}")
        else:
            if args.what in ("keybinding", "all"):
                say("Keybinding removed." if bind_remove() else "No keybinding to remove.")
            if args.what in ("menu", "all"):
                say("Menu entries removed." if menu_remove() else "No menu entries to remove.")
            if args.what in ("hooks", "all"):
                say("Grok hook removed." if hooks_remove() else "No Grok hook to remove.")
    except IntegrateError as err:
        say(f"error: {err}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
