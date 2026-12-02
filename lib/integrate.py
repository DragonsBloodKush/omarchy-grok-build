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


def bind_block(keys: str) -> str:
    keys = normalize_keys(keys)
    return "\n".join([
        f"{B_OPEN}  (managed; remove with: omarchy-grok-build unintegrate)",
        "do",
        "  -- Active only while the plugin is installed and enabled, so disabling or",
        "  -- removing it leaves nothing behind that points at a missing file.",
        '  local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")',
        f"  local launcher = {json.dumps(str(LAUNCHER))}",
        '  local shell_json = io.open(config .. "/omarchy/shell.json", "r")',
        "  local enabled = false",
        "  if shell_json then",
        '    enabled = shell_json:read("*a"):find(' + json.dumps(plugin_id()) + ", 1, true) ~= nil",
        "    shell_json:close()",
        "  end",
        '  local present = io.open(launcher, "r")',
        "  if present then present:close() end",
        "  if enabled and present then",
        f"    o.bind({json.dumps(keys)}, \"Grok Build\", \"'\" .. launcher .. \"' open\")",
        "  end",
        "end",
        f"{B_CLOSE}",
    ]) + "\n"


def bind_present() -> bool:
    text = _read(BIND_FILE)
    return bool(text and B_OPEN in text)


def bind_keys() -> str | None:
    text = _read(BIND_FILE)
    if not text or B_OPEN not in text:
        return None
    m = re.search(r'o\.bind\("([^"]+)", "Grok Build"', text)
    return m.group(1) if m else None


def bind_add(keys: str, force: bool = False) -> str:
    keys = normalize_keys(keys)
    text = _read(BIND_FILE)
    if text is None:
        raise IntegrateError(
            f"{BIND_FILE} not found. This plugin targets Omarchy 4 (Hyprland Lua config); "
            "on older releases add a binding by hand."
        )
    clash = keybinding_conflict(keys)
    if clash and not (force or bind_keys() and normalize_keys(bind_keys()).upper() == keys.upper()):
        raise IntegrateError(f"{keys} is already bound in {clash}. Pick another combination (--keys) or use --force.")
    _check_balanced(text, B_OPEN, B_CLOSE, BIND_FILE)
    had_block = B_OPEN in text
    if had_block:
        text = _remove_bind_block(text)  # re-adding must not grow the file
    else:
        _backup(BIND_FILE, text)
        _note("bindings-added-newline", bool(text) and not text.endswith("\n"))
    sep = ("\n" if text.endswith("\n") else "\n\n") if text else ""
    _write(BIND_FILE, text + sep + bind_block(keys))
    return keys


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
def status() -> dict:
    return {
        "menu": menu_present(),
        "keybinding": bind_present(),
        "keys": bind_keys(),
        "defaultKeys": DEFAULT_KEYS,
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="integrate")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    a = sub.add_parser("add")
    a.add_argument("what", choices=["menu", "keybinding", "all"])
    a.add_argument("--keys", default=DEFAULT_KEYS)
    a.add_argument("--force", action="store_true")
    r = sub.add_parser("remove")
    r.add_argument("what", choices=["menu", "keybinding", "all"], nargs="?", default="all")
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
                keys = bind_add(args.keys, args.force)
                say(f"Keybinding {keys} added to {BIND_FILE}")
            if args.what in ("menu", "all"):
                menu_add()
                say(f"Menu entries added to {MENU_FILE}")
        else:
            if args.what in ("keybinding", "all"):
                say("Keybinding removed." if bind_remove() else "No keybinding to remove.")
            if args.what in ("menu", "all"):
                say("Menu entries removed." if menu_remove() else "No menu entries to remove.")
    except IntegrateError as err:
        say(f"error: {err}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
