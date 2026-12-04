#!/bin/bash
# Test-suite for omarchy-grok-build. Everything runs in a throw-away $HOME; nothing
# touches the real home directory. Needs: bash, python3, jq, gcc, openssl.
#
#   tests/run.sh             offline tests (loopback HTTPS server, compiled fake `grok`)
#   tests/run.sh --online    also does a real install from x.ai into the sandbox
#
# Optional env:
#   OMARCHY_SRC=/path/to/omarchy      run Omarchy's own `omarchy-plugin-validate`
#   MARKETPLACE_SRC=/path/to/omarchy-plugin-marketplace   run the marketplace checks
#   LUPA_PYTHON=/path/to/python       interpreter with `lupa`, to execute the Lua block
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T="$ROOT/tests"
ONLINE=0
[[ ${1:-} == --online ]] && ONLINE=1

pass=0
fail=0
skip=0
ok() { pass=$((pass + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n ${2:-} ]] && printf '       %s\n' "$2"; }
skp() { skip=$((skip + 1)); printf '  \033[33mSKIP\033[0m %s\n' "$1"; }
section() { printf '\n== %s\n' "$1"; }
expect() { # expect "name" cmd...   (cmd must succeed)
  local name=$1
  shift
  local out
  if out=$("$@" 2>&1); then ok "$name"; else bad "$name" "$(head -c 300 <<<"$out")"; fi
}
expect_fail() { # expect_fail "name" cmd...  (cmd must fail)
  local name=$1
  shift
  if "$@" >/dev/null 2>&1; then bad "$name" "unexpectedly succeeded"; else ok "$name"; fi
}

WORK=$(mktemp -d)
SERVER_PID=""
cleanup() {
  [[ -n $SERVER_PID ]] && kill "$SERVER_PID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

REAL_HOME=$HOME

# A fresh simulated Omarchy home, with the plugin "installed" as `omarchy plugin add` would
# (a checkout in ~/.config/omarchy/plugins/<id>; the working tree is copied so uncommitted work is tested) and plugin enabled in shell.json.
new_home() {
  H="$WORK/home-$1"
  rm -rf "$H"
  mkdir -p "$H/.config/hypr" "$H/.config/omarchy/extensions" "$H/.config/omarchy/plugins" "$H/.local/state"
  cp "$T/fixtures/home-config/hypr/bindings.lua" "$H/.config/hypr/bindings.lua"
  cp "$T/fixtures/home-config/omarchy/extensions/omarchy-menu.jsonc" "$H/.config/omarchy/extensions/omarchy-menu.jsonc"
  PID=$(jq -r .id "$ROOT/manifest.json")
  mkdir -p "$H/.config/omarchy/plugins/$PID"
  (cd "$ROOT" && tar --exclude=.git -cf - .) | tar -xf - -C "$H/.config/omarchy/plugins/$PID"
  printf '{"bar":{"layout":{"right":[{"id":"%s"}]}}}\n' "$PID" >"$H/.config/omarchy/shell.json"
  P="$H/.config/omarchy/plugins/$PID"
  export HOME="$H" XDG_CONFIG_HOME="" XDG_STATE_HOME="" OMARCHY_PATH="$T/fixtures/omarchy" STUB_LOG="$WORK/stub-$1.log"
  unset XDG_CONFIG_HOME XDG_STATE_HOME
  : >"$STUB_LOG"
  export PATH="$T/stubs:$ORIG_PATH"
}
ORIG_PATH=$PATH
unset FAKE_GROK_LOG STUB_NO_DASHBOARD GROK_AGENT_DASHBOARD
CLI() { "$P/bin/omarchy-grok-build" "$@"; }
strip_jsonc() { python3 - "$1" <<'PY'
import json, re, sys
t = open(sys.argv[1]).read()
t = re.sub(r'(?m)^\s*//.*$', '', t)
t = re.sub(r',(\s*[}\]])', r'\1', t)
json.loads(t)
print("valid")
PY
}

# --------------------------------------------------------------------------
section "static checks"
if command -v shellcheck >/dev/null; then
  expect "shellcheck bin/omarchy-grok-build" shellcheck -x "$ROOT/bin/omarchy-grok-build"
  expect "shellcheck tests/run.sh" shellcheck -x -e SC2154 "$T/run.sh"
else skp "shellcheck not installed"; fi
expect "python compiles" python3 -m py_compile "$ROOT/lib/grokfetch.py" "$ROOT/lib/integrate.py" "$ROOT/lib/agents.py" "$ROOT/lib/jobs.py" "$T/fake_server.py" "$T/lua_check.py" "$T/fake_grok_headless.py"
expect "committed pin file is sha256 for both Linux arches of 1.0.100" bash -c "jq -e '.algorithm == \"sha256\" and (.versions[\"1.0.100\"][\"linux-x86_64\"] | test(\"^[0-9a-f]{64}$\")) and (.versions[\"1.0.100\"][\"linux-aarch64\"] | test(\"^[0-9a-f]{64}$\"))' '$ROOT/lib/grok-pins.json' >/dev/null"
printf '%s\n' '{"algorithm":"sha256","versions":{"9.9.9":{"linux-x86_64":"0000000000000000000000000000000000000000000000000000000000000000"}}}' >"$WORK/evil-pins.json"
expect "a pin path in the environment is ignored unless the loopback test flag is set" env -u GROKFETCH_TEST_LOOPBACK GROKFETCH_TEST_PINS="$WORK/evil-pins.json" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import grokfetch; p = grokfetch._pins_path(); assert p.name == "grok-pins.json" and "evil" not in str(p), p' "$ROOT/lib"
expect "jobs.py never passes always-approve / bypassPermissions" bash -c "! grep -nE '\"--always-approve\"|\"--yolo\"|\"bypassPermissions\"' '$ROOT/lib/jobs.py' '$ROOT/bin/omarchy-grok-build'"
expect "manifest.json is valid JSON" jq -e . "$ROOT/manifest.json"
expect "no symlinks in the repository" bash -c "[[ -z \$(find '$ROOT' -name .git -prune -o -type l -print -quit) ]]"
expect "entry-point exists and CLI is executable" bash -c "test -f '$ROOT/BarWidget.qml' && test -x '$ROOT/bin/omarchy-grok-build'"
expect "bar widget ships an English i18n catalog (Omarchy plugin guide)" bash -c "jq -e '.\"tooltip.hints\" and .\"tooltip.agentsRunning\".one' '$ROOT/i18n/en.json' >/dev/null"
expect "bar widget uses Translations, sanitizes dynamic text, and brace-escapes the icon glyph" bash -c "
  grep -q 'Commons.Translations' '$ROOT/BarWidget.qml' &&
  grep -q 'function plain' '$ROOT/BarWidget.qml' &&
  grep -q '\\u{F06A9}' '$ROOT/BarWidget.qml'"
if [[ -n ${OMARCHY_SRC:-} && -x $OMARCHY_SRC/bin/omarchy-plugin-validate ]]; then
  expect "omarchy plugin validate (Omarchy's own checker)" "$OMARCHY_SRC/bin/omarchy-plugin-validate" "$ROOT"
else skp "omarchy-plugin-validate (set OMARCHY_SRC)"; fi
if [[ -n ${MARKETPLACE_SRC:-} && -f $MARKETPLACE_SRC/site/assets/js/compat-check.js ]]; then
  expect "marketplace manifest + QML + readiness checks, zero errors/warnings" node "$T/marketplace_check.mjs" "$MARKETPLACE_SRC" "$ROOT"
  expect "marketplace Automated Security Baseline: passed or review-only" node "$T/baseline_check.mjs" "$MARKETPLACE_SRC" "$ROOT"
else skp "marketplace checks (set MARKETPLACE_SRC)"; fi

# --------------------------------------------------------------------------
section "integration: menu + keybinding (Omarchy-like \$HOME)"
new_home int
B0=$(sha256sum "$HOME/.config/hypr/bindings.lua" | cut -d' ' -f1)
M0=$(sha256sum "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" | cut -d' ' -f1)

expect "conflict with an Omarchy default is refused" bash -c "! '$P/bin/omarchy-grok-build' integrate keybinding --yes --keys 'SUPER + SHIFT + B'"
expect "conflict check normalises modifier order" bash -c "[[ \$(python3 '$P/lib/integrate.py' check-keys 'shift+super+b' | jq -r .free) == false ]]"
expect "commented-out bind in a default file is not a conflict" bash -c "[[ \$(python3 '$P/lib/integrate.py' check-keys 'SUPER + SHIFT + K' | jq -r .free) == true ]]"
expect "conflict with the user's own binding is refused" bash -c "! '$P/bin/omarchy-grok-build' integrate keybinding --yes --keys 'SUPER + ALT + J'"
expect "key spec without modifier is refused" bash -c "! '$P/bin/omarchy-grok-build' integrate keybinding --yes --keys 'K'"
expect "refused attempts changed nothing" bash -c "[[ \$(sha256sum '$HOME/.config/hypr/bindings.lua' | cut -d' ' -f1) == $B0 ]]"

expect "integrate all (assume yes)" CLI integrate all --yes
expect "bindings.lua has exactly one marker block" bash -c "[[ \$(grep -c '>>> omarchy-grok-build >>>' '$HOME/.config/hypr/bindings.lua') == 1 ]]"
expect "menu extension has exactly one marker block" bash -c "[[ \$(grep -c '>>> omarchy-grok-build >>>' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc') == 1 ]]"
expect "menu file is still valid JSONC" bash -c "$(declare -f strip_jsonc); strip_jsonc '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
expect "menu rows: Trigger and Update entries, gated on plugin being enabled" bash -c "
  grep -q '\"trigger.grok-build\"' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' &&
  grep -q '\"update.grok-build\"' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' &&
  grep -q '\"trigger.grok-build-dispatch\"' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' &&
  grep -q '\"trigger.grok-build-resume\"' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' &&
  grep -q 'shell.json' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
expect "user's own entries and comments survive" bash -c "grep -q 'personal.notes' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' && grep -q 'Extend the Quickshell Omarchy menu' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
expect "user's own binding survives" grep -q 'SUPER + ALT + J' "$HOME/.config/hypr/bindings.lua"
expect "status reports both integrations" bash -c "[[ \$('$P/bin/omarchy-grok-build' status --json --no-check | jq -r '.integration.menu and .integration.keybinding') == true ]]"

HASH1="$(sha256sum "$HOME/.config/hypr/bindings.lua" "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc")"
CLI integrate all --yes >/dev/null 2>&1
expect "integrate is idempotent (files byte-identical on re-run)" bash -c "[[ \"\$(sha256sum '$HOME/.config/hypr/bindings.lua' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc')\" == \"$HASH1\" ]]"
expect "three bindings by default: open, dispatch, resume" bash -c "
  grep -q '{ \"SUPER + SHIFT + K\", \"Grok Build\", \"open\" }' '$HOME/.config/hypr/bindings.lua' &&
  grep -q '{ \"SUPER + ALT + SHIFT + K\", \"Grok Build: dispatch a task\", \"dispatch\" }' '$HOME/.config/hypr/bindings.lua' &&
  grep -q '{ \"SUPER + CTRL + SHIFT + K\", \"Grok Build: resume a session\", \"resume\" }' '$HOME/.config/hypr/bindings.lua'"
CLI integrate keybinding --yes --keys "SUPER + CTRL + ALT + K" >/dev/null 2>&1
expect "re-binding to another combo replaces the block (still one), others kept" bash -c "[[ \$(grep -c '>>> omarchy-grok-build >>>' '$HOME/.config/hypr/bindings.lua') == 1 ]] && grep -q '\"SUPER + CTRL + ALT + K\", \"Grok Build\"' '$HOME/.config/hypr/bindings.lua' && grep -q 'SUPER + ALT + SHIFT + K' '$HOME/.config/hypr/bindings.lua'"
CLI integrate keybinding --yes >/dev/null 2>&1
expect "a later plain re-run keeps the combo you chose" grep -q '"SUPER + CTRL + ALT + K", "Grok Build"' "$HOME/.config/hypr/bindings.lua"
expect_fail "the same combo for two actions is refused" CLI integrate keybinding --yes --dispatch-keys "SUPER + CTRL + ALT + K"
CLI integrate keybinding --yes --keys "SUPER + SHIFT + K" >/dev/null 2>&1

LUAPY=${LUPA_PYTHON:-python3}
if "$LUAPY" -c 'import lupa' 2>/dev/null; then
  expect "Lua block parses and binds all three when plugin enabled+present" "$LUAPY" "$T/lua_check.py" "$HOME/.config/hypr/bindings.lua" "$HOME" bound:3
  printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME/.config/omarchy/shell.json"
  expect "Lua block binds nothing once plugin is disabled (id gone from shell.json)" "$LUAPY" "$T/lua_check.py" "$HOME/.config/hypr/bindings.lua" "$HOME" unbound
  printf '{"x":["%s"]}\n' "$PID" >"$HOME/.config/omarchy/shell.json"
  mv "$P/bin" "$P/bin.gone"
  expect "Lua block binds nothing once the plugin folder is gone" "$LUAPY" "$T/lua_check.py" "$HOME/.config/hypr/bindings.lua" "$HOME" unbound
  mv "$P/bin.gone" "$P/bin"
else skp "Lua execution check (pip install lupa; set LUPA_PYTHON)"; fi

expect "unintegrate" CLI unintegrate
expect "bindings.lua restored byte-for-byte" bash -c "[[ \$(sha256sum '$HOME/.config/hypr/bindings.lua' | cut -d' ' -f1) == $B0 ]]"
expect "menu file restored byte-for-byte" bash -c "[[ \$(sha256sum '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' | cut -d' ' -f1) == $M0 ]]"
expect "unintegrate twice is a harmless no-op" CLI unintegrate
expect "backups of the originals were kept" bash -c "ls '$HOME/.local/state/omarchy-grok-build/backups/' | grep -q bindings.lua"

section "integration: edge cases"
new_home edge
printf '{\n  "a": {"label":"A","action":"true"}\n}' >"$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" # no trailing newline, no trailing comma
printf 'o.bind("SUPER + ALT + J", "Mine", "true")' >"$HOME/.config/hypr/bindings.lua"            # no trailing newline
E_M0=$(sha256sum "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" | cut -d" " -f1)
E_B0=$(sha256sum "$HOME/.config/hypr/bindings.lua" | cut -d" " -f1)
CLI integrate all --yes >/dev/null 2>&1
expect "menu stays valid JSON when the last user row has no comma" bash -c "$(declare -f strip_jsonc); strip_jsonc '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
CLI unintegrate >/dev/null 2>&1
expect "menu restored byte-for-byte (no trailing newline case)" bash -c "[[ \$(sha256sum '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' | cut -d' ' -f1) == $E_M0 ]]"
expect "bindings restored byte-for-byte (no trailing newline case)" bash -c "[[ \$(sha256sum '$HOME/.config/hypr/bindings.lua' | cut -d' ' -f1) == $E_B0 ]]"

new_home nofile
rm -f "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
CLI integrate menu --yes >/dev/null 2>&1
expect "creates the menu extension file when absent, valid JSON" bash -c "$(declare -f strip_jsonc); strip_jsonc '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
CLI unintegrate menu >/dev/null 2>&1
expect "and removes it again (we created it, nothing else in it)" bash -c "[[ ! -e '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' ]]"

new_home link
mkdir -p "$HOME/dotfiles"
mv "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" "$HOME/dotfiles/menu.jsonc"
ln -s "$HOME/dotfiles/menu.jsonc" "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
L0=$(sha256sum "$HOME/dotfiles/menu.jsonc" | cut -d' ' -f1)
CLI integrate menu --yes >/dev/null 2>&1
expect "symlinked (stow-style) menu file: link kept, target edited" bash -c "[[ -L '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' ]] && grep -q 'omarchy-grok-build' '$HOME/dotfiles/menu.jsonc'"
CLI unintegrate menu >/dev/null 2>&1
expect "symlinked target restored byte-for-byte" bash -c "[[ \$(sha256sum '$HOME/dotfiles/menu.jsonc' | cut -d' ' -f1) == $L0 ]]"

new_home broken
CLI integrate keybinding --yes >/dev/null 2>&1
sed -i '/<<< omarchy-grok-build/d' "$HOME/.config/hypr/bindings.lua"
expect "an unbalanced marker is refused instead of guessed at" bash -c "! '$P/bin/omarchy-grok-build' unintegrate keybinding"

new_home nobind
rm -f "$HOME/.config/hypr/bindings.lua"
expect "missing bindings.lua gives a clear error, creates nothing" bash -c "! '$P/bin/omarchy-grok-build' integrate keybinding --yes 2>&1 && [[ ! -e '$HOME/.config/hypr/bindings.lua' ]]"

# --------------------------------------------------------------------------
section "installer: loopback HTTPS server, compiled fake grok (offline)"
mkdir -p "$WORK/srv" "$WORK/certs"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=localhost" \
  -addext "subjectAltName=IP:127.0.0.1,DNS:localhost" -keyout "$WORK/certs/k.pem" -out "$WORK/certs/c.pem" >/dev/null 2>&1
write_pins() { # SHA-256 of every fake ELF in the test server dir, without running it
  python3 - "$WORK/pins.json" "$WORK/srv" <<'PY'
import gzip, hashlib, json, sys
from pathlib import Path
dest, srv = sys.argv[1], Path(sys.argv[2])
versions = {}
prefix, suffix = "grok-", "-linux-x86_64.gz"
for gz in sorted(srv.glob(prefix + "*" + suffix)):
    ver = gz.name[len(prefix):-len(suffix)]
    digest = hashlib.sha256()
    with gzip.open(gz, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            digest.update(chunk)
    versions[ver] = {"linux-x86_64": digest.hexdigest()}
Path(dest).write_text(json.dumps({"algorithm": "sha256", "versions": versions}, indent=2) + "\n")
PY
}
build_fake() { # version dir [tag]
  gcc -DFAKE_VERSION="\"$1\"" -DFAKE_TAG="\"${3:-testbuild}\"" -o "$2/grok-$1-linux-x86_64" "$T/fake_grok.c" && gzip -kf "$2/grok-$1-linux-x86_64" && rm "$2/grok-$1-linux-x86_64" && write_pins
}
build_fake 9.9.9 "$WORK/srv"
echo 9.9.9 >"$WORK/srv/stable"
PORT=$((20000 + RANDOM % 20000))
start_server() { # mode
  [[ -n $SERVER_PID ]] && kill "$SERVER_PID" 2>/dev/null && wait "$SERVER_PID" 2>/dev/null
  python3 "$T/fake_server.py" "$PORT" "$WORK/certs/c.pem" "$WORK/certs/k.pem" "$WORK/srv" "$1" &
  SERVER_PID=$!
  for _ in $(seq 40); do
    (echo >/dev/tcp/127.0.0.1/"$PORT") 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}
net_env() {
  export GROKFETCH_TEST_LOOPBACK=1 GROKFETCH_TEST_CA="$WORK/certs/c.pem"
  export GROKFETCH_TEST_PRIMARY="https://127.0.0.1:$PORT/cli"
  export GROKFETCH_TEST_GCS_DOWNLOAD="https://127.0.0.1:$PORT/bucket/cli"
  export GROKFETCH_TEST_GCS_META="https://127.0.0.1:$PORT/storage/v1/b/bucket/o"
  export GROKFETCH_TEST_PINS="$WORK/pins.json"
}
FETCH() { python3 "$ROOT/lib/grokfetch.py" "$@"; }

new_home inst
net_env
start_server good || bad "test server did not start"
expect "fresh install succeeds" FETCH install
expect "binary runs and reports 9.9.9" bash -c "[[ \$('$HOME/.grok/bin/grok' --version) == 'grok 9.9.9 (testbuild)' ]]"
expect "layout matches xAI's: relative link into ~/.grok/downloads" bash -c "[[ \$(readlink '$HOME/.grok/bin/grok') == ../downloads/grok-linux-x86_64 ]]"
expect "the .local/bin/grok link is created (Omarchy puts that folder on PATH)" bash -c "[[ \$(readlink '$HOME/.local/bin/grok') == '$HOME/.grok/bin/grok' ]]"
expect "no shell rc file was touched or created" bash -c "! ls '$HOME'/.bashrc '$HOME'/.zshrc '$HOME'/.profile '$HOME'/.bash_profile 2>/dev/null"
expect "state records the sha256 and the pinned-digest verification" bash -c "jq -e '.sha256[\"9.9.9\"] | length == 64' '$HOME/.local/state/omarchy-grok-build/installed.json' && jq -e '.verified | test(\"pinned sha256\")' '$HOME/.local/state/omarchy-grok-build/installed.json'"
expect "no temp files left in downloads" bash -c "[[ -z \$(ls -A '$HOME/.grok/downloads' | grep -v '^grok-linux') ]]"
S1=$(stat -c '%i:%Y' "$HOME/.grok/downloads/grok-linux-x86_64")
expect "second run is a no-op (idempotent)" bash -c "FETCH() { python3 '$ROOT/lib/grokfetch.py' \"\$@\"; }; FETCH install 2>&1 | grep -q 'already installed'"
expect "binary file untouched by the no-op run" bash -c "[[ \$(stat -c '%i:%Y' '$HOME/.grok/downloads/grok-linux-x86_64') == $S1 ]]"
expect "check reports up to date" bash -c "[[ \$(python3 '$ROOT/lib/grokfetch.py' check | jq -r .updateAvailable) == false ]]"

build_fake 9.9.10 "$WORK/srv"; echo 9.9.10 >"$WORK/srv/stable"
expect "check reports the update" bash -c "[[ \$(python3 '$ROOT/lib/grokfetch.py' check | jq -r .updateAvailable) == true ]]"
expect "update to 9.9.10" FETCH install
expect "now runs 9.9.10, state has both hashes" bash -c "[[ \$('$HOME/.grok/bin/grok' --version) == *9.9.10* ]] && jq -e '.sha256 | length == 2' '$HOME/.local/state/omarchy-grok-build/installed.json'"

# a pre-existing foreign ~/.local/bin/grok must never be replaced
new_home foreign
net_env
mkdir -p "$HOME/.local/bin"; printf '#!/bin/sh\necho mine\n' >"$HOME/.local/bin/grok"; chmod +x "$HOME/.local/bin/grok"
FETCH install >/dev/null 2>&1
expect "an existing ~/.local/bin/grok of the user's is left alone" bash -c "[[ \$('$HOME/.local/bin/grok') == mine ]]"

# tamper: CDN serves bad bytes, bucket good -> falls back and succeeds
new_home tamper1
net_env
start_server cdn-bad
OUT=$(FETCH install 2>&1)
expect "CDN copy tampered: MD5 mismatch reported" grep -q 'MD5 mismatch' <<<"$OUT"
expect "...and the bucket copy (same checks) was installed instead" bash -c "[[ \$('$HOME/.grok/bin/grok' --version) == *9.9.10* ]]"

# tamper: everything bad -> fail, nothing installed
new_home tamper2
net_env
start_server all-bad
expect_fail "all copies tampered: install fails" FETCH install
expect "and nothing was installed, no temp files left" bash -c "[[ ! -e '$HOME/.grok/bin/grok' && -z \$(ls -A '$HOME/.grok/downloads') ]]"

# tamper while an install exists: existing install must survive
new_home tamper3
net_env
start_server good
FETCH install >/dev/null 2>&1
build_fake 9.9.11 "$WORK/srv"; echo 9.9.11 >"$WORK/srv/stable"
start_server all-bad
FETCH install >/dev/null 2>&1
expect "failed update leaves the working install in place" bash -c "[[ \$('$HOME/.grok/bin/grok' --version) == *9.9.10* ]]"

# pin: same version number, different bytes than recorded -> refused
new_home pin
net_env
start_server good
FETCH install >/dev/null 2>&1                                  # installs 9.9.11, records its SHA-256
FETCH install --version 9.9.10 --force >/dev/null 2>&1         # user steps back to an older release
build_fake 9.9.11 "$WORK/srv" rebuilt                          # server now serves different bytes for 9.9.11; pin tracks the new bytes
OUT=$(FETCH install 2>&1 || true)
expect "update to a version whose bytes differ from the recorded SHA-256 is refused" bash -c "grep -q 'different SHA-256' <<<\"\$1\"" _ "$OUT"
expect "refusal left the older working binary in place" bash -c "[[ \$('$HOME/.grok/bin/grok' --version) == *9.9.10* ]]"
build_fake 9.9.11 "$WORK/srv"                                  # restore original bytes

# first install: bucket MD5 and a previously saved digest are not integrity
build_fake 9.9.12 "$WORK/srv"
echo 9.9.12 >"$WORK/srv/stable"
HASH12=$(jq -r '.versions["9.9.12"]["linux-x86_64"]' "$WORK/pins.json")
python3 - "$WORK/pins.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["versions"].pop("9.9.12", None)
json.dump(data, open(path, "w"))
PY
new_home unpinned
net_env
start_server good
mkdir -p "$HOME/.local/state/omarchy-grok-build"
jq -n --arg h "$HASH12" '{sha256: {"9.9.12": $h}}' >"$HOME/.local/state/omarchy-grok-build/installed.json"
rm -f "$WORK/ran-unpinned"
OUT=$(FAKE_GROK_RAN="$WORK/ran-unpinned" FETCH install 2>&1 || true)
expect "first install without a pinned digest is refused" bash -c "grep -q 'no SHA-256 pinned' <<<\"\$1\" && grep -q 'will not be run' <<<\"\$1\"" _ "$OUT"
expect "a saved digest is not first-install integrity, and the file is never executed" bash -c "[[ ! -e '$WORK/ran-unpinned' && ! -e '$HOME/.grok/bin/grok' ]]"
python3 - "$WORK/pins.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["versions"]["9.9.12"] = {"linux-x86_64": "0" * 64}
json.dump(data, open(path, "w"))
PY
rm -f "$WORK/ran-mismatch"
OUT=$(FAKE_GROK_RAN="$WORK/ran-mismatch" FETCH install 2>&1 || true)
expect "bucket MD5 is not enough: a different SHA-256 than the pin is refused" bash -c "grep -q 'does not match the SHA-256 pinned' <<<\"\$1\" && grep -q 'was not run' <<<\"\$1\"" _ "$OUT"
expect "the mismatched download is never executed" bash -c "[[ ! -e '$WORK/ran-mismatch' && ! -e '$HOME/.grok/bin/grok' ]]"
OUT=$(FAKE_GROK_RAN="$WORK/ran-mismatch" FETCH install --force 2>&1 || true)
expect "--force does not skip the pinned digest and still does not run the file" bash -c "grep -q 'was not run' <<<\"\$1\" && [[ ! -e '$WORK/ran-mismatch' ]]" _ "$OUT"
write_pins
rm -f "$WORK/ran-ok"
OUT=$(FAKE_GROK_RAN="$WORK/ran-ok" FETCH install 2>&1 || true)
expect "a matching pin is accepted before the binary is run" bash -c "grep -q 'SHA-256 matches the digest pinned' <<<\"\$1\" && [[ -s '$WORK/ran-ok' ]]" _ "$OUT"
expect "and the installed binary reports 9.9.12" bash -c "[[ \$('$HOME/.grok/bin/grok' --version) == *9.9.12* ]]"

# transport rules
expect_fail "plain http is refused (no fallback to it either)" env GROKFETCH_TEST_PRIMARY="http://127.0.0.1:$PORT/cli" GROKFETCH_TEST_GCS_DOWNLOAD="http://127.0.0.1:$PORT/bucket/cli" python3 "$ROOT/lib/grokfetch.py" latest
expect_fail "unexpected hosts are refused" env GROKFETCH_TEST_PRIMARY="https://example.com/cli" GROKFETCH_TEST_GCS_DOWNLOAD="https://example.org/cli" python3 "$ROOT/lib/grokfetch.py" latest
expect_fail "invalid version string is refused" python3 "$ROOT/lib/grokfetch.py" install --version '1.0.0; rm -rf /'
cp "$WORK/srv/grok-9.9.9-linux-x86_64.gz" "$WORK/srv/grok-8.8.8-linux-x86_64.gz"
python3 - "$WORK/srv/grok-8.8.8-linux-x86_64.gz" <<'PY'
import gzip, sys
open(sys.argv[1], "wb").write(gzip.compress(b"#!/bin/sh\necho not elf\n"))
PY
write_pins
new_home notelf
net_env
start_server good
OUT=$(python3 "$ROOT/lib/grokfetch.py" install --version 8.8.8 2>&1 || true)
expect "a non-ELF payload is refused even with a matching MD5 and pin" bash -c "grep -q 'not a 64-bit little-endian ELF' <<<\"\$1\"" _ "$OUT"
expect "no half-installed state after the refusal" bash -c "[[ ! -e '$HOME/.grok/bin/grok' ]]"
build_fake 7.7.7 "$WORK/srv"
mv "$WORK/srv/grok-7.7.7-linux-x86_64.gz" "$WORK/srv/grok-7.7.8-linux-x86_64.gz"
write_pins
new_home wrongver
net_env
OUT=$(python3 "$ROOT/lib/grokfetch.py" install --version 7.7.8 2>&1 || true)
expect "binary reporting a different version than requested is refused after the pin matches" bash -c "grep -q 'binary reports version' <<<\"\$1\"" _ "$OUT"

section "CLI behaviour with stubs"
new_home cli
net_env
start_server good
echo 9.9.10 >"$WORK/srv/stable"
expect "status --json before install says not installed" bash -c "[[ \$('$P/bin/omarchy-grok-build' status --json --no-check | jq -r .installed) == false ]]"
expect "install via CLI" CLI install
expect "status --json after install" bash -c "[[ \$('$P/bin/omarchy-grok-build' status --json | jq -r '[.installed,.version,.source,.updateAvailable]|join(\",\")') == true,9.9.10,managed,false ]]"
echo 9.9.11 >"$WORK/srv/stable"; build_fake 9.9.11 "$WORK/srv" 2>/dev/null; rm -f "$HOME/.local/state/omarchy-grok-build/latest.json"
expect "status flags an available update" bash -c "[[ \$('$P/bin/omarchy-grok-build' status --json | jq -r .updateAvailable) == true ]]"
expect "--no-check never touches the network (server stopped)" bash -c "kill $SERVER_PID; wait $SERVER_PID 2>/dev/null; [[ \$('$P/bin/omarchy-grok-build' status --json --no-check | jq -r .version) == 9.9.10 ]]"
SERVER_PID=""
CLI open >/dev/null 2>&1
expect "open uses omarchy-launch-tui with the absolute grok path and an app-id" grep -q "omarchy-launch-tui \[--app-id=org.omarchy.grok\] \[--title=Grok Build\] \[$HOME/.grok/bin/grok\]" "$STUB_LOG"
: >"$STUB_LOG"
mv "$HOME/.grok" "$HOME/.grok.moved"; rm -f "$HOME/.local/bin/grok"
CLI open >/dev/null 2>&1
expect "open with grok missing starts the installer in a floating terminal" grep -q "omarchy-launch-floating-terminal-with-presentation.*omarchy-grok-build.* install" "$STUB_LOG"
mv "$HOME/.grok.moved" "$HOME/.grok"; ln -s "$HOME/.grok/bin/grok" "$HOME/.local/bin/grok"

# a distro/pacman-style grok elsewhere is respected, never overwritten
new_home pkg
mkdir -p "$WORK/fakeusr/bin"; gcc -DFAKE_VERSION='"1.2.3"' -o "$WORK/fakeusr/bin/grok" "$T/fake_grok.c"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = "-Qo" ] && exit 0\nexit 1\n' >"$WORK/fakeusr/bin/pacman"; chmod +x "$WORK/fakeusr/bin/pacman"
export PATH="$WORK/fakeusr/bin:$PATH"
expect "package-managed grok is detected and left to the package manager" bash -c "[[ \$('$P/bin/omarchy-grok-build' status --json --no-check | jq -r .source) == package ]] && '$P/bin/omarchy-grok-build' update | grep -q 'omarchy update' && [[ ! -e '$HOME/.grok/bin/grok' ]]"

# --------------------------------------------------------------------------
section "keybindings: conflicts, upgrade from 0.1"
new_home keys
B0=$(sha256sum "$HOME/.config/hypr/bindings.lua" | cut -d' ' -f1)
printf 'o.bind("SUPER + ALT + SHIFT + K", "My own", "true")\n' >>"$HOME/.config/hypr/bindings.lua"
K0=$(sha256sum "$HOME/.config/hypr/bindings.lua" | cut -d' ' -f1)
OUT=$(CLI integrate keybinding --yes 2>&1)
expect "a default combo you already use is skipped, never replaced" bash -c "grep -q 'Skipped Grok Build: dispatch a task' <<<\"\$1\" && ! grep -q '\"dispatch\" }' '$HOME/.config/hypr/bindings.lua' && grep -q '\"open\" }' '$HOME/.config/hypr/bindings.lua'" _ "$OUT"
expect "your own binding is still there, once" bash -c "[[ \$(grep -c 'SUPER + ALT + SHIFT + K' '$HOME/.config/hypr/bindings.lua') == 1 ]]"
CLI unintegrate keybinding >/dev/null 2>&1
expect "...and unintegrate restores the file exactly" bash -c "[[ \$(sha256sum '$HOME/.config/hypr/bindings.lua' | cut -d' ' -f1) == $K0 ]]"
expect_fail "an explicitly requested combo that is taken refuses the whole change" CLI integrate keybinding --yes --dispatch-keys "SUPER + ALT + SHIFT + K"
expect "...and changed nothing" bash -c "[[ \$(sha256sum '$HOME/.config/hypr/bindings.lua' | cut -d' ' -f1) == $K0 ]]"
expect "'none' leaves an action unbound" bash -c "'$P/bin/omarchy-grok-build' integrate keybinding --yes --dispatch-keys none --resume-keys none >/dev/null 2>&1 && [[ \$(grep -c '\"Grok Build' '$HOME/.config/hypr/bindings.lua') == 1 ]]"
CLI unintegrate keybinding >/dev/null 2>&1

# a 0.1 block (single o.bind, user-chosen combo) is upgraded in place, combo kept
new_home upgrade
B0=$(sha256sum "$HOME/.config/hypr/bindings.lua" | cut -d' ' -f1)
{
  printf '\n-- >>> omarchy-grok-build >>>  (managed; remove with: omarchy-grok-build unintegrate)\ndo\n'
  printf '  local launcher = "%s"\n  o.bind("SUPER + CTRL + ALT + G", "Grok Build", "'"'"'" .. launcher .. "'"'"' open")\nend\n' "$P/bin/omarchy-grok-build"
  printf -- '-- <<< omarchy-grok-build <<<\n'
} >>"$HOME/.config/hypr/bindings.lua"
expect "0.1 block: its combo is read back" bash -c "[[ \$(python3 '$P/lib/integrate.py' status | jq -r .bindings.open) == 'SUPER + CTRL + ALT + G' ]]"
CLI integrate keybinding --yes >/dev/null 2>&1
expect "upgrade keeps the 0.1 combo and adds dispatch + resume, one block" bash -c "
  [[ \$(grep -c '>>> omarchy-grok-build >>>' '$HOME/.config/hypr/bindings.lua') == 1 ]] &&
  grep -q '\"SUPER + CTRL + ALT + G\", \"Grok Build\", \"open\"' '$HOME/.config/hypr/bindings.lua' &&
  grep -q '\"dispatch\" }' '$HOME/.config/hypr/bindings.lua' && grep -q '\"resume\" }' '$HOME/.config/hypr/bindings.lua'"
CLI unintegrate keybinding >/dev/null 2>&1
expect "unintegrate after the upgrade restores the pre-0.1 file" bash -c "[[ \$(sha256sum '$HOME/.config/hypr/bindings.lua' | cut -d' ' -f1) == $B0 ]]"

# --------------------------------------------------------------------------
section "Grok hook (opt-in waiting count)"
new_home hooks
mkdir -p "$HOME/.grok"
expect "integrate hooks writes its own file" CLI integrate hooks --yes
HF="$HOME/.grok/hooks/omarchy-grok-build.json"
expect "hook file is valid JSON with the documented events" bash -c "jq -e '.hooks | has(\"Notification\") and has(\"UserPromptSubmit\") and has(\"PostToolUse\") and has(\"StopCancelled\") and has(\"SessionEnd\")' '$HF' >/dev/null && [[ \$(jq -r '.hooks.Notification[0].matcher' '$HF') == 'permission_prompt|elicitation_dialog|idle_prompt' ]]"
expect "hook has no Stop gate (never on Grok's critical path)" bash -c "jq -e '.hooks | has(\"Stop\") | not' '$HF' >/dev/null"
HOOKCMD=$(jq -r '.hooks.Notification[0].hooks[0].command' "$HF")
exec -a grok-fake-tui sleep 300 &
TUIPID=$!
printf '[{"session_id":"s-live","pid":%d,"cwd":"/tmp","opened_at":"2026-12-01T00:00:00Z"},{"session_id":"s-dead","pid":999999,"cwd":"/tmp","opened_at":"2026-12-01T00:00:00Z"},{"session_id":"s-live","pid":%d,"cwd":"/tmp","opened_at":"2026-12-01T00:00:00Z"}]' "$TUIPID" "$TUIPID" >"$HOME/.grok/active_sessions.json"
expect "running: live TUI session counted once, dead PID ignored" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r '.running') == 1 ]]"
echo '{"hookEventName":"notification","notificationType":"permission_prompt","sessionId":"s-live"}' | sh -c "$HOOKCMD"
expect "permission prompt -> 1 waiting" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r '[.waiting, .waitingTracked] | join(\",\")') == 1,true ]]"
echo '{"hook_event_name":"PostToolUse","sessionId":"s-live"}' | sh -c "$HOOKCMD"
expect "tool ran (approved) -> 0 waiting (Claude-style event name)" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .waiting) == 0 ]]"
echo '{"hookEventName":"notification","notificationType":"elicitation_dialog","sessionId":"s-live"}' | sh -c "$HOOKCMD"
echo '{"hookEventName":"stop_cancelled","sessionId":"s-live","subagentType":"explore"}' | sh -c "$HOOKCMD"
expect "a question waits; a subagent's event does not clear the session" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .waiting) == 1 ]]"
echo '{"hookEventName":"notification","notificationType":"idle_prompt","sessionId":"s-live"}' | sh -c "$HOOKCMD"
expect "idle_prompt clears it" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .waiting) == 0 ]]"
echo '{"hookEventName":"notification","notificationType":"permission_prompt","sessionId":"../../etc/x"}' | sh -c "$HOOKCMD"
expect "a hostile session id writes nothing" bash -c "[[ -z \$(ls -A '$HOME/.local/state/omarchy-grok-build/attention/') ]]"
expect "garbage on stdin: exit 0, no output" bash -c "[[ -z \$(echo 'not json' | sh -c \"\$1\") ]]" _ "$HOOKCMD"
echo '{"hookEventName":"notification","notificationType":"permission_prompt","sessionId":"s-gone"}' | sh -c "$HOOKCMD"
touch -d '10 minutes ago' "$HOME/.local/state/omarchy-grok-build/attention/s-gone.json"
expect "a waiting marker of a session that closed is not counted and is cleaned up" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .waiting) == 0 && ! -e '$HOME/.local/state/omarchy-grok-build/attention/s-gone.json' ]]"
chmod 500 "$HOME/.local/state/omarchy-grok-build/attention"
echo '{"hookEventName":"notification","notificationType":"permission_prompt","sessionId":"s-live"}' | sh -c "$HOOKCMD"
expect "state folder not writable (sandboxed session): falls back to a private temp folder" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .waiting) == 1 ]] && [[ \$(stat -c %a \"\${TMPDIR:-/tmp}/omarchy-grok-build-\$(id -u)/attention\") == 700 ]]"
chmod 700 "$HOME/.local/state/omarchy-grok-build/attention"
echo '{"hookEventName":"session_end","sessionId":"s-live"}' | sh -c "$HOOKCMD"
expect "session end clears it everywhere" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .waiting) == 0 ]]"
exec -a sleeper sleep 300 &
OTHERPID=$!
printf '[{"session_id":"s-reused","pid":%d,"cwd":"/tmp","opened_at":"2026-12-01T00:00:00Z"}]' "$OTHERPID" >"$HOME/.grok/active_sessions.json"
expect "a recycled PID that is not grok is not counted" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .running) == 0 ]]"
kill "$TUIPID" "$OTHERPID" 2>/dev/null
mv "$P" "$P.gone"
expect "plugin folder gone: the hook command exits 0, silently" bash -c "[[ -z \$(echo '{}' | sh -c \"\$1\" 2>&1) ]]" _ "$HOOKCMD"
mv "$P.gone" "$P"
echo '{"hooks":{}}' >"$HOME/.grok/hooks/other.json"
expect "unintegrate hooks removes only its own file" bash -c "'$P/bin/omarchy-grok-build' unintegrate hooks >/dev/null 2>&1 && [[ ! -e '$HF' && -e '$HOME/.grok/hooks/other.json' ]]"
echo '{"hooks":{"Stop":[]}}' >"$HF"
expect_fail "a foreign file under our name is never overwritten" CLI integrate hooks --yes
expect "...nor deleted" bash -c "! '$P/bin/omarchy-grok-build' unintegrate hooks >/dev/null 2>&1; [[ -e '$HF' ]]"
rm -f "$HF"

# --------------------------------------------------------------------------
section "today's tokens and sessions (Grok's local files)"
new_home usage
S="$HOME/.grok/sessions/%2Fhome%2Fx%2Fproj"
mkdir -p "$S/a1" "$S/a2" "$S/old" "$S/sub" "$S/bad"
NOW=$(date -u +%Y-%m-%dT%H:%M:%S+00:00)
YDAY=$(date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%S+00:00)
cat >"$S/a1/usage.json" <<JSON
{"sessionId":"a1","turns":[
 {"turnNumber":1,"endedAt":"$NOW","inputTokens":1000,"cachedReadTokens":400,"outputTokens":100,"totalTokens":1100,
  "modelUsage":{"grok-4.7":{"inputTokens":1000,"cachedReadTokens":400,"outputTokens":100,"cacheCreationTokens":50}}},
 {"turnNumber":2,"endedAt":"$YDAY","inputTokens":99999,"outputTokens":1,"totalTokens":100000}]}
JSON
# a fork repeats its parent's turn verbatim, then adds its own
cat >"$S/a2/usage.json" <<JSON
{"sessionId":"a2","turns":[
 {"turnNumber":1,"endedAt":"$NOW","inputTokens":1000,"cachedReadTokens":400,"outputTokens":100,"totalTokens":1100,
  "modelUsage":{"grok-4.7":{"inputTokens":1000,"cachedReadTokens":400,"outputTokens":100,"cacheCreationTokens":50}}},
 {"turnNumber":2,"endedAt":"$NOW","inputTokens":"lots","outputTokens":true,"totalTokens":-5}]}
JSON
echo '{"turns":[{"endedAt":"'"$YDAY"'","inputTokens":5}]}' >"$S/old/usage.json"; touch -d '2 days ago' "$S/old/usage.json"
echo 'not json' >"$S/bad/usage.json"
expect "tokens today: 1150 (cache writes counted, other days and fork copies not, junk ignored)" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .tokensToday) == 1150 ]]"
expect "second read hits the cache and agrees" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r .tokensToday) == 1150 && -s '$HOME/.local/state/omarchy-grok-build/tokens-cache.json' ]]"
mkdir -p "$HOME/proj"
printf '{"info":{"id":"a1","cwd":"%s"},"session_summary":"first prompt","generated_title":"Fix the login bug","created_at":"%s","updated_at":"%s","last_active_at":"%s","num_messages":3,"current_model_id":"g"}' "$HOME/proj" "$YDAY" "$YDAY" "$YDAY" >"$S/a1/summary.json"
printf '{"info":{"id":"a2","cwd":"%s"},"session_summary":"newer one","created_at":"%s","updated_at":"%s","num_messages":3,"current_model_id":"g"}' "$HOME/proj" "$NOW" "$NOW" >"$S/a2/summary.json"
printf '{"info":{"id":"sub","cwd":"%s"},"session_summary":"x","session_kind":"subagent","created_at":"%s","updated_at":"%s","num_messages":1,"current_model_id":"g"}' "$HOME/proj" "$NOW" "$NOW" >"$S/sub/summary.json"
printf '{"info":{"id":"../../x","cwd":"%s"},"session_summary":"x","created_at":"%s","updated_at":"%s","num_messages":1,"current_model_id":"g"}' "$HOME/proj" "$NOW" "$NOW" >"$S/bad/summary.json"
expect "sessions: newest first, titles, subagents and unsafe ids left out" bash -c "[[ \$(python3 '$P/lib/agents.py' sessions | jq -r '.sessionId + \"=\" + .title' | paste -sd,) == 'a2=newer one,a1=Fix the login bug' ]]"

# --------------------------------------------------------------------------
section "project-aware open (focused terminal's folder)"
new_home open
mkdir -p "$HOME/.grok/bin" "$HOME/Code/alpha" "$HOME/Code/beta"
git -C "$HOME/Code/alpha" init -q; git -C "$HOME/Code/beta" init -q
cp "$T/fake_grok_headless.py" "$HOME/.grok/bin/grok"
(script -qfc "cd '$HOME/Code/beta' && exec bash --norc --noprofile -i" /dev/null </dev/zero >/dev/null 2>&1 &)
sleep 1
TERMPID=$(pgrep -n -f "script -qfc cd '$HOME/Code/beta'")
export STUB_ACTIVE_PID=$TERMPID
expect "focused-cwd reads the shell's folder in the focused terminal" bash -c "[[ \$(python3 '$P/lib/agents.py' focused-cwd) == '$HOME/Code/beta' ]]"
: >"$STUB_LOG"; CLI open >/dev/null 2>&1
expect "SUPER+SHIFT+K action: Grok's agents view (grok dashboard) opens in that folder" grep -q "omarchy-launch-tui \[--app-id=org.omarchy.grok\] \[--title=Grok Build\] \[$HOME/.grok/bin/grok\] \[dashboard\] cwd=\[$HOME/Code/beta\]" "$STUB_LOG"
: >"$STUB_LOG"; CLI open --chat >/dev/null 2>&1
expect "open --chat: the plain chat, no dashboard argument" grep -q "\[$HOME/.grok/bin/grok\] cwd=\[$HOME/Code/beta\]" "$STUB_LOG"
mkdir -p "$HOME/.config/omarchy-grok-build"; echo 'open_view=chat' >"$HOME/.config/omarchy-grok-build/config"
: >"$STUB_LOG"; CLI open >/dev/null 2>&1
expect "open_view=chat switches the agents view off" bash -c "grep -q 'cwd=\[$HOME/Code/beta\]' '$STUB_LOG' && ! grep -q dashboard '$STUB_LOG'"
echo 'open_view=chat' >"$HOME/.config/omarchy-grok-build/config"; : >"$STUB_LOG"; CLI open --agents >/dev/null 2>&1
expect "open --agents overrides open_view=chat for one launch" grep -q "\[dashboard\] cwd=" "$STUB_LOG"
rm -f "$HOME/.config/omarchy-grok-build/config"
: >"$STUB_LOG"; STUB_NO_DASHBOARD=1 CLI open >/dev/null 2>&1
expect "a grok without the dashboard subcommand: plain chat" bash -c "grep -q 'cwd=\[$HOME/Code/beta\]' '$STUB_LOG' && ! grep -q dashboard '$STUB_LOG'"
: >"$STUB_LOG"; GROK_AGENT_DASHBOARD=0 CLI open >/dev/null 2>&1
expect "GROK_AGENT_DASHBOARD=0 (Grok's own off switch): plain chat" bash -c "! grep -q dashboard '$STUB_LOG' && grep -q omarchy-launch-tui '$STUB_LOG'"
printf '[ui]\nenabled = false\n[dashboard]\nenabled = false\n' >"$HOME/.grok/config.toml"
: >"$STUB_LOG"; CLI open >/dev/null 2>&1
expect "[dashboard] enabled = false in Grok's config.toml: plain chat" bash -c "! grep -q dashboard '$STUB_LOG' && grep -q omarchy-launch-tui '$STUB_LOG'"
printf '[ui]\nenabled = false\n[dashboard]\npreview = true\n' >"$HOME/.grok/config.toml"
: >"$STUB_LOG"; CLI open >/dev/null 2>&1
expect "...but another section's enabled = false does not turn it off" grep -q "\[dashboard\] cwd=" "$STUB_LOG"
rm -f "$HOME/.grok/config.toml"
: >"$STUB_LOG"; CLI open -- "fix the build" >/dev/null 2>&1
expect "a prompt for grok means the chat view (the dashboard takes none)" bash -c "grep -q '\[fix the build\] cwd=' '$STUB_LOG' && ! grep -q dashboard '$STUB_LOG'"
export STUB_ACTIVE_PID=$$
expect_fail "a window that is not a terminal's shell gives no folder" python3 "$P/lib/agents.py" focused-cwd
: >"$STUB_LOG"; CLI open >/dev/null 2>&1
expect "...and grok opens in \$HOME" grep -q "cwd=\[$HOME\]" "$STUB_LOG"
mkdir -p "$HOME/.config/omarchy-grok-build"; echo 'open_fallback=picker' >"$HOME/.config/omarchy-grok-build/config"
echo alpha >"$WORK/picks"; export STUB_PICKS="$WORK/picks"
: >"$STUB_LOG"; CLI open >/dev/null 2>&1
expect "open_fallback=picker: Omarchy's menu offers recent projects and grok opens in the pick" grep -q "cwd=\[$HOME/Code/alpha\]" "$STUB_LOG"
: >"$STUB_LOG"; CLI open --dir "$HOME/Code/beta" -- --continue >/dev/null 2>&1
expect "open --dir D -- args: folder and grok args passed through" grep -q "\[$HOME/.grok/bin/grok\] \[--continue\] cwd=\[$HOME/Code/beta\]" "$STUB_LOG"
kill "$TERMPID" 2>/dev/null; unset STUB_ACTIVE_PID

# --------------------------------------------------------------------------
section "quick dispatch (headless grok in the background, fake grok)"
new_home disp
mkdir -p "$HOME/.grok/bin" "$HOME/Code/alpha" "$HOME/notgit"
git -C "$HOME/Code/alpha" init -q
cp "$T/fake_grok_headless.py" "$HOME/.grok/bin/grok"
export FAKE_GROK_LOG="$WORK/grok-disp.log"; : >"$FAKE_GROK_LOG"
wait_job() { # wait_job ID -> final status
  local st
  for _ in $(seq 1 100); do
    st=$(python3 "$P/lib/jobs.py" show "$1" | jq -r .status)
    [[ $st != running && $st != starting ]] && { echo "$st"; return 0; }
    sleep 0.1
  done
  echo "$st"
}
last_job() { python3 "$P/lib/jobs.py" list --limit 1 | jq -r .id; }
: >"$STUB_LOG"
CLI dispatch --task "x" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
expect "not signed in: no run, sign-in is offered instead" bash -c "[[ -z \$(python3 '$P/lib/jobs.py' list) ]] && grep -q 'Sign in to Grok first' '$STUB_LOG' && grep -q 'omarchy-launch-floating-terminal-with-presentation.*login' '$STUB_LOG'"
echo '{}' >"$HOME/.grok/auth.json"
: >"$STUB_LOG"
expect "dispatch --task --dir --mode read starts a job" CLI dispatch --task "--version update explain the repo" --dir "$HOME/Code/alpha" --mode read
J=$(last_job)
ST=$(wait_job "$J")
expect "job finishes: done" test "$ST" = "done"
ARGV=$(tail -1 "$FAKE_GROK_LOG")
expect "headless call: prompt via --prompt-file (a task starting with -- or a command word stays text)" bash -c "jq -e '.argv | index(\"--prompt-file\") and (index(\"-p\") | not)' <<<'$ARGV' >/dev/null && [[ \$(cat '$HOME/.local/state/omarchy-grok-build/jobs/$J/prompt.txt') == '--version update explain the repo' ]]"
expect "read mode: --permission-mode default, no sandbox flag, no worktree" bash -c "jq -e '(.argv | join(\" \")) as \$a | (\$a | test(\"--permission-mode default\")) and (\$a | test(\"--sandbox|--worktree|--always-approve|--yolo\") | not)' <<<'$ARGV' >/dev/null"
expect "headless call: --output-format json, --no-auto-update, our own session UUID, --cwd" bash -c "jq -e '(.argv | join(\" \")) | test(\"--output-format json\") and test(\"--no-auto-update\") and test(\"--session-id [0-9a-f-]{36}\") and test(\"--cwd $HOME/Code/alpha\")' <<<'$ARGV' >/dev/null"
expect "job folder is private (0700), prompt/result 0600" bash -c "[[ \$(stat -c %a '$HOME/.local/state/omarchy-grok-build/jobs/$J') == 700 && \$(stat -c %a '$HOME/.local/state/omarchy-grok-build/jobs/$J/prompt.txt') == 600 && \$(stat -c %a '$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md') == 600 ]]"
expect "start toast, then a completion notification with Open session / Show result actions" bash -c "
  grep -q 'omarchy-notification-send .*\[--transient\] \[Grok is working on alpha\]' '$STUB_LOG' &&
  grep -q \"\[Grok finished: alpha\] \[All good: 3 files read.\] \[--action\] \[Open session\] \[$P/bin/omarchy-grok-build\] \[job-open\] \[--action\] \[Show result\] \[$P/bin/omarchy-grok-build\] \[job-result\] \[--with\] \[$J\]\" '$STUB_LOG'"
expect "result.md has the answer and the resume command" bash -c "grep -q 'All good: 3 files read.' '$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md' && grep -q 'grok --resume' '$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md'"
SID=$(python3 "$P/lib/jobs.py" show "$J" | jq -r .sessionId)
: >"$STUB_LOG"; CLI job-open "$J" >/dev/null 2>&1
expect "notification click (job-open) resumes that session in its folder" grep -q "omarchy-launch-tui .*\[$HOME/.grok/bin/grok\] \[--resume\] \[$SID\] cwd=\[$HOME/Code/alpha\]" "$STUB_LOG"
: >"$STUB_LOG"; CLI job-result "$J" >/dev/null 2>&1
expect "Show result opens result.md in a pager window" grep -q "omarchy-launch-tui \[--app-id=org.omarchy.grok-result\] \[--title=Grok result\] \[less\] \[-R\] \[$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md\]" "$STUB_LOG"
expect_fail "job ids are validated (no path tricks)" CLI job-result "../../../etc"

CLI dispatch --task "make it better" --dir "$HOME/Code/alpha" --mode worktree >/dev/null 2>&1
J=$(last_job); wait_job "$J" >/dev/null; ARGV=$(tail -1 "$FAKE_GROK_LOG")
expect "worktree mode: acceptEdits + --worktree=omarchy-<id> + --sandbox workspace" bash -c "jq -e '(.argv | join(\" \")) | test(\"--permission-mode acceptEdits\") and test(\"--worktree=omarchy-[0-9a-f]{6}\") and test(\"--sandbox workspace\")' <<<'$ARGV' >/dev/null"
: >"$STUB_LOG"; CLI job-open "$J" >/dev/null 2>&1
expect "worktree job opens in the worktree Grok reported (result cwd)" grep -q "cwd=\[$HOME/.grok/worktrees/alpha/omarchy-" "$STUB_LOG"
CLI dispatch --task "auto please" --dir "$HOME/Code/alpha" --mode auto >/dev/null 2>&1
J=$(last_job); wait_job "$J" >/dev/null; ARGV=$(tail -1 "$FAKE_GROK_LOG")
expect "auto mode: --permission-mode auto + --worktree=omarchy-<id> + --sandbox workspace, never --always-approve" bash -c "jq -e '(.argv | join(\" \")) as \$a | (\$a | test(\"--permission-mode auto\")) and (\$a | test(\"--worktree=omarchy-[0-9a-f]{6}\")) and (\$a | test(\"--sandbox workspace\")) and (\$a | test(\"--always-approve|--yolo|bypassPermissions\") | not)' <<<'$ARGV' >/dev/null"
CLI dispatch --task "auto in place" --dir "$HOME/Code/alpha" --mode auto-edit >/dev/null 2>&1
J=$(last_job); wait_job "$J" >/dev/null; ARGV=$(tail -1 "$FAKE_GROK_LOG")
expect "auto-edit: --permission-mode auto, sandbox, no worktree, never --always-approve" bash -c "jq -e '(.argv | join(\" \")) as \$a | (\$a | test(\"--permission-mode auto\")) and (\$a | test(\"--sandbox workspace\")) and (\$a | test(\"--worktree|--always-approve|--yolo\") | not)' <<<'$ARGV' >/dev/null"
# jobs.py itself still refuses (the CLI offers a fallback before calling it)
printf 'x\n' >"$WORK/task.txt"
expect_fail "jobs.py still refuses to start a worktree outside a git repo" python3 "$P/lib/jobs.py" start --dir "$HOME/notgit" --mode worktree --task-file "$WORK/task.txt" --grok "$HOME/.grok/bin/grok" --launcher "$P/bin/omarchy-grok-build"
expect_fail "jobs.py still refuses to start auto (worktree) outside a git repo" python3 "$P/lib/jobs.py" start --dir "$HOME/notgit" --mode auto --task-file "$WORK/task.txt" --grok "$HOME/.grok/bin/grok" --launcher "$P/bin/omarchy-grok-build"
: >"$STUB_LOG"
printf 'Read-only\n' >"$WORK/picks"; export STUB_PICKS="$WORK/picks"
expect "worktree on a non-git folder: a notification and a fallback picker, not a silent failure" bash -c "
  '$P/bin/omarchy-grok-build' dispatch --task x --dir '$HOME/notgit' --mode worktree >/dev/null 2>&1
  grep -q \"That folder isn't a git repository\" '$STUB_LOG' &&
  grep -q 'omarchy-menu-select \[Grok Build: this folder isn.t a git repo\]' '$STUB_LOG' &&
  ! grep 'omarchy-menu-select \[Grok Build: this folder' '$STUB_LOG' | grep -q 'git worktree'"
J=$(last_job); wait_job "$J" >/dev/null
expect "...and the pick (read-only) is what actually ran" bash -c "[[ \$(python3 '$P/lib/jobs.py' show '$J' | jq -r .mode) == read ]]"
expect_fail "unknown mode is refused" CLI dispatch --task "x" --dir "$HOME/Code/alpha" --mode yolo
mkdir -p "$HOME/.config/omarchy-grok-build"; printf 'dispatch_sandbox=off\ndispatch_model=grok-4.7\ndispatch_max_turns=12\n' >"$HOME/.config/omarchy-grok-build/config"
CLI dispatch --task "edit it" --dir "$HOME/Code/alpha" --mode edit >/dev/null 2>&1
J=$(last_job); wait_job "$J" >/dev/null; ARGV=$(tail -1 "$FAKE_GROK_LOG")
expect "edit mode with config: acceptEdits, sandbox off, model and max turns passed" bash -c "jq -e '(.argv | join(\" \")) as \$a | (\$a | test(\"--permission-mode acceptEdits\")) and (\$a | test(\"--model grok-4.7\")) and (\$a | test(\"--max-turns 12\")) and (\$a | test(\"--sandbox|--worktree\") | not)' <<<'$ARGV' >/dev/null"
printf 'dispatch_model=x;rm -rf ~\n' >"$HOME/.config/omarchy-grok-build/config"
: >"$STUB_LOG"
CLI dispatch --task "x" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job); ST=$(wait_job "$J")
expect "a malformed config value stops the run before grok, with a notification" bash -c "[[ '$ST' == failed ]] && ! grep -q 'rm -rf' '$FAKE_GROK_LOG' && grep -q 'Grok task failed: alpha.*invalid dispatch_model' '$STUB_LOG'"
rm -f "$HOME/.config/omarchy-grok-build/config"

: >"$STUB_LOG"
CLI dispatch --task "please FAIL" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job); ST=$(wait_job "$J")
expect "a failing run: status failed, critical notification with Grok's error" bash -c "[[ '$ST' == failed ]] && grep -q '\[critical\] \[Grok task failed: alpha\] \[Couldn.t start session: simulated failure\]' '$STUB_LOG'"

cat >"$WORK/check_tail.py" <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import jobs
p = Path(sys.argv[2])
p.write_bytes(b"HEAD-ONLY\n" + (b"x" * (5 * 1024 * 1024)) + b"\nend-line-one\nend-line-two\n")
text = jobs._tail(p, lines=2)
assert text == "end-line-one\nend-line-two", text
raw = jobs._read_tail(p, jobs.TAIL_BYTES)
assert "HEAD-ONLY" not in raw
assert len(raw.encode()) <= jobs.TAIL_BYTES
PY
expect "failure handling reads a short tail of a large stderr, not the head" python3 "$WORK/check_tail.py" "$P/lib" "$WORK/big-stderr.log"

: >"$STUB_LOG"
CLI dispatch --task "please HUGE" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job); ST=$(wait_job "$J")
cat >"$WORK/check_huge.py" <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import jobs
jd = Path(sys.argv[2])
out = (jd / "result.json").stat().st_size
err = (jd / "stderr.log").stat().st_size
assert out == jobs.MAX_STDOUT_BYTES, out
assert err == jobs.MAX_STDERR_BYTES, err
stderr = (jd / "stderr.log").read_bytes()
assert b"HEAD-MARKER" not in stderr, "stderr kept the head as well as the tail"
assert b"TAIL-MARKER unique-failure-tail" in stderr
md = (jd / "result.md").read_text()
assert "TAIL-MARKER unique-failure-tail" in md
assert "HEAD-MARKER" not in md
job = json.loads((jd / "job.json").read_text())
assert job.get("status") == "failed", job.get("status")
assert job.get("outputTruncated") is True
PY
expect "huge job output is capped and the failure text is the stderr tail" python3 "$WORK/check_huge.py" "$P/lib" "$HOME/.local/state/omarchy-grok-build/jobs/$J"
expect "huge job status is failed" test "$ST" = "failed"

: >"$STUB_LOG"
CLI dispatch --task "please PERMISSION" --dir "$HOME/Code/alpha" --mode worktree >/dev/null 2>&1
J=$(last_job); ST=$(wait_job "$J")
expect "a tool that needs approval: needs-approval, not failed (exit 0)" bash -c "[[ '$ST' == needs-approval ]]"
expect "...result.md says Stopped: needed approval for Execute whoami, with a hint" bash -c "
  grep -q 'Stopped: needed approval for Execute whoami' '$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md' &&
  grep -q 'Open the session' '$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md' &&
  grep -q 'pick Auto' '$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md' &&
  ! grep -q 'Status: failed (exit 0' '$HOME/.local/state/omarchy-grok-build/jobs/$J/result.md'"
expect "...and the notification is a stop, not a failure" bash -c "grep -q '\[Grok stopped: alpha\] \[Needed approval for Execute whoami. Open the session to approve it, or dispatch again with Auto.\]' '$STUB_LOG' && ! grep -q 'Grok task failed' '$STUB_LOG'"
expect "jobs.py never records --always-approve even after a permission stop" bash -c "! grep -q -- '--always-approve' '$FAKE_GROK_LOG'"

: >"$STUB_LOG"
OMARCHY_GROK_BUILD_TIMEOUT_SECONDS=1 CLI dispatch --task "SLEEP 30" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job)
sleep 0.5
expect "while it runs, the bar counts it as a running, dispatched agent" bash -c "[[ \$(python3 '$P/lib/agents.py' status --json | jq -r '[.running,.dispatched]|join(\",\")') == 1,1 ]]"
: >"$STUB_LOG"; CLI job-open "$J" >/dev/null 2>&1
expect "opening a job that still runs shows its progress instead of a second grok" bash -c "grep -q 'Grok is still working' '$STUB_LOG' && grep -q 'grok-result' '$STUB_LOG'"
ST=$(wait_job "$J")
expect "timeout: grok gets SIGINT (as Ctrl+C), status timeout, notification says so" bash -c "[[ '$ST' == timeout ]] && grep -q 'Grok timed out: alpha' '$STUB_LOG'"
CLI dispatch --task "SLEEP 30" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job); sleep 0.5
expect "jobs.py cancel stops a running job" python3 "$P/lib/jobs.py" cancel "$J"
ST=$(wait_job "$J")
expect "...which ends as failed (cancelled), not lost" test "$ST" = "failed"

# A grandchild that inherits the pipes used to block the output readers forever,
# so the job stayed "running". The child sleeps 120s; the job must finish much sooner.
wait_terminal() { # id; sets TERMINAL_STATUS and ELAPSED in this shell
  local start now st
  start=$(date +%s)
  st=starting
  for _ in $(seq 1 40); do
    st=$(python3 "$P/lib/jobs.py" show "$1" | jq -r .status)
    [[ $st != running && $st != starting ]] && break
    sleep 0.5
  done
  now=$(date +%s)
  ELAPSED=$((now - start))
  TERMINAL_STATUS=$st
}
stop_child() {
  local p
  [[ -f $1 ]] || return 0
  p=$(cat "$1" 2>/dev/null || true)
  [[ -n $p ]] && kill -9 "$p" 2>/dev/null || true
}
export FAKE_GROK_CHILD_PID="$WORK/hold-child"
rm -f "$FAKE_GROK_CHILD_PID"
CLI dispatch --task "please HOLDPIPE" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job)
wait_terminal "$J"
expect "a child holding the output pipes cannot keep the job running" bash -c "[[ '$TERMINAL_STATUS' == done && $ELAPSED -lt 20 ]]"
CHILD=$(cat "$FAKE_GROK_CHILD_PID" 2>/dev/null || true)
expect "that child was stopped with the process group" bash -c "[[ -n '$CHILD' ]] && ! kill -0 '$CHILD' 2>/dev/null"
stop_child "$FAKE_GROK_CHILD_PID"

rm -f "$FAKE_GROK_CHILD_PID"
CLI dispatch --task "please HOLDSESSION" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job)
wait_terminal "$J"
CHILD=$(cat "$FAKE_GROK_CHILD_PID" 2>/dev/null || true)
expect "a grandchild that left the process group still cannot hold the job open" bash -c "[[ '$TERMINAL_STATUS' == done && $ELAPSED -lt 20 ]]"
expect "that grandchild was not in the group, so it was still alive" bash -c "[[ -n '$CHILD' ]] && kill -0 '$CHILD' 2>/dev/null"
stop_child "$FAKE_GROK_CHILD_PID"

rm -f "$FAKE_GROK_CHILD_PID"
OMARCHY_GROK_BUILD_TIMEOUT_SECONDS=1 CLI dispatch --task "please HOLDTIMEOUT" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job)
wait_terminal "$J"
CHILD=$(cat "$FAKE_GROK_CHILD_PID" 2>/dev/null || true)
expect "when the deadline expires, a pipe-holding child still ends as timed out" bash -c "[[ '$TERMINAL_STATUS' == timeout && $ELAPSED -lt 20 ]]"
expect "the timed-out run stopped that child with the process group" bash -c "[[ -n '$CHILD' ]] && ! kill -0 '$CHILD' 2>/dev/null"
stop_child "$FAKE_GROK_CHILD_PID"
unset FAKE_GROK_CHILD_PID

export STUB_NO_ACTIONS=1; : >"$STUB_LOG"
CLI dispatch --task "older omarchy" --dir "$HOME/Code/alpha" --mode read >/dev/null 2>&1
J=$(last_job); wait_job "$J" >/dev/null
expect "older Omarchy without --action: falls back to a click that opens the session" grep -q "\[Grok finished: alpha\] .*\[--exec\] \[$P/bin/omarchy-grok-build\] \[job-open\] \[$J\]" "$STUB_LOG"
unset STUB_NO_ACTIONS


# default is auto (worktree + --permission-mode auto); dispatch_ask_mode=no skips the picker on a git repo
mkdir -p "$HOME/.config/omarchy-grok-build"; echo 'dispatch_ask_mode=no' >"$HOME/.config/omarchy-grok-build/config"
: >"$STUB_LOG"
CLI dispatch --task "default auto" --dir "$HOME/Code/alpha" >/dev/null 2>&1
J=$(last_job); wait_job "$J" >/dev/null
expect "dispatch_ask_mode=no on a git repo: auto, no permissions picker" bash -c "[[ \$(python3 '$P/lib/jobs.py' show '$J' | jq -r .mode) == auto ]] && ! grep -q 'what may this task change' '$STUB_LOG'"
: >"$STUB_LOG"
printf 'Edit files in place\n' >"$WORK/picks"; export STUB_PICKS="$WORK/picks"
CLI dispatch --task "no-git default" --dir "$HOME/notgit" >/dev/null 2>&1
J=$(last_job); wait_job "$J" >/dev/null
expect "dispatch_ask_mode=no on a non-git folder: still notifies and offers in-place or read-only" bash -c "grep -q \"That folder isn't a git repository\" '$STUB_LOG' && [[ \$(python3 '$P/lib/jobs.py' show '$J' | jq -r .mode) == edit ]]"
rm -f "$HOME/.config/omarchy-grok-build/config"
unset STUB_PICKS

# the one-line menu UI (opt-in; the default is now Grok's agents view)
mkdir -p "$HOME/.config/omarchy-grok-build"; echo 'dispatch_ui=menu' >"$HOME/.config/omarchy-grok-build/config"
: >"$STUB_LOG"
printf 'alpha\nEdit in a new git worktree\n' >"$WORK/picks"; export STUB_PICKS="$WORK/picks" STUB_INPUT="add a README section"
expect "desktop flow (dispatch_ui=menu): prompt -> project picker -> permissions picker -> job" CLI dispatch
J=$(last_job); wait_job "$J" >/dev/null
expect "...with the picked project and mode" bash -c "[[ \$(python3 '$P/lib/jobs.py' show '$J' | jq -r '[.project,.mode,.task]|join(\",\")') == 'alpha,worktree,add a README section' ]]"
expect "the input prompt is the instruction plus an example, not a bare 'Grok task…'" bash -c "grep -q 'omarchy-menu-input \[Describe what Grok should do, e.g. fix the failing tests\]' '$STUB_LOG'"
expect "the project picker uses a clear Grok Build header" bash -c "grep -q 'omarchy-menu-select \[Grok Build: pick a project\]' '$STUB_LOG'"
expect "...and the permissions picker lists Auto first, then worktree, under a clear header" bash -c "grep 'omarchy-menu-select \[Grok Build: what may this task change?\]' '$STUB_LOG' | grep -q 'what may this task change?\] \[.*Auto in a new git worktree.*Edit in a new git worktree.*Read-only'"
: >"$STUB_LOG"; export STUB_INPUT=""
CLI dispatch >/dev/null 2>&1
expect "cancelling the prompt starts nothing" bash -c "! grep -q 'Grok is working' '$STUB_LOG'"
rm -f "$HOME/.config/omarchy-grok-build/config"
unset STUB_INPUT STUB_PICKS
: >"$STUB_LOG"
CLI dispatch >/dev/null 2>&1
expect "default dispatch (no args): Grok's agents view, no form and no job" bash -c "
  grep -q '\[--app-id=org.omarchy.grok\]' '$STUB_LOG' &&
  grep -q '\[dashboard\] cwd=' '$STUB_LOG' &&
  ! grep -q omarchy-menu-input '$STUB_LOG' &&
  ! grep -q -- '--form' '$STUB_LOG'"
expect "jobs lists them" bash -c "[[ \$('$P/bin/omarchy-grok-build' jobs --list | wc -l) -ge 8 ]]"

# --------------------------------------------------------------------------
section "dispatch window (floating terminal + gum form)"
new_home win
mkdir -p "$HOME/.grok/bin" "$HOME/Code/alpha" "$HOME/Code/beta" "$HOME/notgit"
git -C "$HOME/Code/alpha" init -q; git -C "$HOME/Code/beta" init -q
cp "$T/fake_grok_headless.py" "$HOME/.grok/bin/grok"; echo '{}' >"$HOME/.grok/auth.json"
export FAKE_GROK_LOG="$WORK/grok-win.log"; : >"$FAKE_GROK_LOG"
export PATH="$T/stubs-gum:$PATH" GUM_SCRIPT="$WORK/gum-script"
: >"$STUB_LOG"
CLI dispatch >/dev/null 2>&1
expect "keybinding path: opens Grok's agents view, not the form" bash -c "
  grep -q '\[--app-id=org.omarchy.grok\]' '$STUB_LOG' &&
  grep -q '\[dashboard\]' '$STUB_LOG' &&
  ! grep -q omarchy-menu-input '$STUB_LOG' &&
  ! grep -q -- '--form' '$STUB_LOG'"
expect "...and starts no job by itself" bash -c "[[ -z \$(python3 '$P/lib/jobs.py' list) ]]"
mkdir -p "$HOME/.config/omarchy-grok-build"; echo 'dispatch_ui=form' >"$HOME/.config/omarchy-grok-build/config"
: >"$STUB_LOG"; CLI dispatch >/dev/null 2>&1
expect "dispatch_ui=form: a floating Omarchy terminal running the form, not the one-line box" bash -c "
  grep -q \"omarchy-launch-tui \\[--app-id=org.omarchy.terminal\\] \\[--title=Grok Build: dispatch\\] \\[$P/bin/omarchy-grok-build\\] \\[dispatch\\] \\[--form\\]\" '$STUB_LOG' &&
  ! grep -q omarchy-menu-input '$STUB_LOG'"
: >"$STUB_LOG"; CLI dispatch --task "from the bar" >/dev/null 2>&1
expect "arguments given up front are forwarded to the window" grep -q "\\[--form\\] .*\\[--task\\] \\[from the bar\\]" "$STUB_LOG"
rm -f "$HOME/.config/omarchy-grok-build/config"
mkdir -p "$HOME/.config/omarchy-grok-build"; echo 'dispatch_ui=menu' >"$HOME/.config/omarchy-grok-build/config"
: >"$STUB_LOG"; STUB_INPUT="" CLI dispatch >/dev/null 2>&1
expect "dispatch_ui=menu keeps Omarchy's one-line prompt" bash -c "grep -q omarchy-menu-input '$STUB_LOG' && ! grep -q 'org.omarchy.terminal' '$STUB_LOG'"
rm -f "$HOME/.config/omarchy-grok-build/config"

# the form itself, driven by a scripted gum
printf 'first line\\nsecond line\nalpha\nAuto\nyes\n' >"$GUM_SCRIPT"
: >"$STUB_LOG"
expect "form: task -> project -> permissions -> confirm -> job" CLI dispatch --form --first "$HOME/Code/beta"
J=$(python3 "$P/lib/jobs.py" list --limit 1 | jq -r .id); [[ -n $J ]] && for _ in $(seq 1 100); do [[ $(python3 "$P/lib/jobs.py" show "$J" | jq -r .status) =~ ^(running|starting)$ ]] || break; sleep 0.1; done
expect "...a multi-line task arrives intact, in Auto, on the picked project" bash -c "[[ \$(python3 '$P/lib/jobs.py' show '$J' | jq -r '[.project,.mode]|join(\",\")') == 'alpha,auto' ]] && [[ \$(cat '$HOME/.local/state/omarchy-grok-build/jobs/$J/prompt.txt') == \$'first line\\nsecond line' ]]"
expect "step 1 is a text area (gum write) with a title and an example" bash -c "grep -q 'gum write \\[--header\\] \\[What should Grok do?\\] \\[--placeholder\\] \\[Describe the task, e.g. fix the failing tests in api/\\]' '$STUB_LOG'"
expect "step 2 is a filter list led by the folder of the terminal you were in, plus Home and Other" bash -c "grep 'rows=' '$STUB_LOG' | head -1 | grep -q 'beta  (focused terminal).*alpha.*Home folder.*Other folder'"
expect "step 3 offers Auto first, then worktree" bash -c "grep 'rows=' '$STUB_LOG' | sed -n 2p | grep -q '^rows=.*Auto in a new git worktree.*Edit in a new git worktree.* | .*Read-only'"
expect "step 3's header says what it is" grep -q "3 of 3 · What may Grok change?" "$STUB_LOG"
expect "the confirm step shows a summary and asks to Start" bash -c "grep -q 'Access   Auto in a new git worktree' '$STUB_LOG' && grep -q 'gum confirm \\[--affirmative\\] \\[Start\\] \\[--negative\\] \\[Cancel\\]' '$STUB_LOG'"
expect "no --always-approve anywhere on the way" bash -c "! grep -q -- '--always-approve' '$FAKE_GROK_LOG'"

N0=$(python3 "$P/lib/jobs.py" list | wc -l)
printf 'CANCEL\n' >"$GUM_SCRIPT"; CLI dispatch --form >/dev/null 2>&1
printf 'a task\nalpha\nworktree\nno\n' >"$GUM_SCRIPT"; CLI dispatch --form >/dev/null 2>&1
printf 'a task\nCANCEL\n' >"$GUM_SCRIPT"; CLI dispatch --form >/dev/null 2>&1
expect "cancel at the task, the project or the confirm: nothing starts" bash -c "[[ \$(python3 '$P/lib/jobs.py' list | wc -l) == $N0 ]]"
printf '\n \nretry task\nalpha\nRead-only\nyes\n' >"$GUM_SCRIPT"
expect "an empty task asks again instead of starting" CLI dispatch --form
J=$(python3 "$P/lib/jobs.py" list --limit 1 | jq -r .id)
expect "...and the second try is what runs (read-only picked)" bash -c "[[ \$(python3 '$P/lib/jobs.py' show '$J' | jq -r '[.task,.mode]|join(\",\")') == 'retry task,read' ]]"

: >"$STUB_LOG"
printf 'x\nOther folder\n%s\nRead-only\nyes\n' "$HOME/notgit" >"$GUM_SCRIPT"
CLI dispatch --form >/dev/null 2>&1
expect "Other folder + a non-git folder: the form says so and offers Auto in place, not a worktree" bash -c "
  grep -q 'Not a git repo: what may Grok change' '$STUB_LOG' &&
  ! grep 'rows=' '$STUB_LOG' | tail -1 | grep -q worktree &&
  grep 'rows=' '$STUB_LOG' | tail -1 | grep -q 'Auto in place' &&
  [[ \$(python3 '$P/lib/jobs.py' list --limit 1 | jq -r .project) == notgit ]]"
printf 'x\nOther folder\n/no/such/folder\nCANCEL\n' >"$GUM_SCRIPT"; : >"$STUB_LOG"
CLI dispatch --form >/dev/null 2>&1
expect "Other folder: a path that is not a folder is refused with a message" grep -q "Not a folder: /no/such/folder" "$STUB_LOG"

N0=$(python3 "$P/lib/jobs.py" list | wc -l)
printf 'alpha\nyes\n' >"$GUM_SCRIPT"; : >"$STUB_LOG"
CLI dispatch --form --task "given up front" --mode read >/dev/null 2>&1
expect "values given up front are not asked again (only the project here)" bash -c "! grep -q 'gum write' '$STUB_LOG' && grep -q '2 of 3 · Which project?' '$STUB_LOG' && ! grep -q '3 of 3' '$STUB_LOG'"
: >"$STUB_LOG"; : >"$GUM_SCRIPT"
CLI dispatch --form --task "all given" --mode read --dir "$HOME/Code/alpha" >/dev/null 2>&1
expect "everything given up front: no questions at all, it just starts" bash -c "! grep -q 'gum filter\\|gum choose\\|gum write\\|gum confirm' '$STUB_LOG' && [[ \$(python3 '$P/lib/jobs.py' list | wc -l) == $((N0 + 2)) ]]"
expect "an error in the window keeps it open until a key is pressed (and exits non-zero)" bash -c "! '$P/bin/omarchy-grok-build' dispatch --form --task x --dir /no/such/dir </dev/null >'$WORK/win-err.txt' 2>&1 && grep -q 'Press any key' '$WORK/win-err.txt'"
sleep 1.5
export PATH="${PATH#"$T"/stubs-gum:}"; unset GUM_SCRIPT

if [[ -n ${GUM_BIN:-} && -x ${GUM_BIN:-} ]]; then
  # a real gum (GUM_BIN=/path/to/gum): the same flags as above, driven through a pty
  expect "real gum accepts every flag the form passes" bash -c "
    d=\$(mktemp -d); ln -s '$GUM_BIN' \$d/gum
    for args in 'write --header H --placeholder P --width 60 --height 9 --char-limit 4000 --help' \\
                'filter --header H --placeholder P --height 14 --help' 'choose --header H --height 15 --help' \\
                'input --header H --placeholder P --width 60 --help' 'confirm --affirmative A --negative B --help' \\
                'style --bold --border rounded --padding \"0 2\" --width 50 --faint --help'; do
      \$d/gum \$args >/dev/null 2>&1 || { echo \"flags rejected: \$args\"; exit 1; }
    done; rm -rf \$d"
else skp "real gum flags (set GUM_BIN=/path/to/gum)"; fi

# --------------------------------------------------------------------------
section "one-click resume"
: >"$STUB_LOG"
SID=$(python3 "$P/lib/agents.py" sessions --limit 50 | jq -r 'select(.cwd == "'"$HOME/Code/alpha"'") | .sessionId' | head -1)
expect "resume ID reopens that session in its project folder" bash -c "'$P/bin/omarchy-grok-build' resume '$SID' >/dev/null 2>&1; grep -q \"\[--resume\] \[$SID\] cwd=\[$HOME/Code/alpha\]\" '$STUB_LOG'"
printf 'Fake: retry task\n' >"$WORK/picks"; export STUB_PICKS="$WORK/picks"
: >"$STUB_LOG"; CLI resume >/dev/null 2>&1
expect "resume picker (Omarchy menu): titles with project and age; the pick is resumed" bash -c "grep -q 'omarchy-menu-select \[Grok Build: resume a session\]' '$STUB_LOG' && grep -q 'alpha · ' '$STUB_LOG' && grep -q '\[--resume\] \[' '$STUB_LOG'"
unset STUB_PICKS
expect_fail "unknown session id: refused" CLI resume 0000-nope
expect_fail "a session id with path or shell characters is refused" CLI resume '../x;ls'

section "uninstall"
new_home un
net_env
start_server good
CLI install >/dev/null 2>&1
CLI integrate all --yes >/dev/null 2>&1
CLI integrate hooks --yes >/dev/null 2>&1
mkdir -p "$HOME/.grok"; echo '{"secret":"x"}' >"$HOME/.grok/auth.json"; echo "keep" >"$HOME/.grok/config-keep"
expect "uninstall --remove-grok --yes" CLI uninstall --remove-grok --yes
expect "Grok hook file removed" bash -c "[[ ! -e '$HOME/.grok/hooks/omarchy-grok-build.json' ]]"
expect "menu and keybinding reverted" bash -c "! grep -q omarchy-grok-build '$HOME/.config/hypr/bindings.lua' && ! grep -q omarchy-grok-build '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
expect "managed binary and ~/.local/bin link removed" bash -c "[[ ! -e '$HOME/.grok/bin/grok' && ! -e '$HOME/.local/bin/grok' && ! -e '$HOME/.grok/downloads/grok-linux-x86_64' ]]"
expect "sign-in and settings in ~/.grok were NOT touched" bash -c "[[ -f '$HOME/.grok/auth.json' && -f '$HOME/.grok/config-keep' ]]"
expect "plugin disabled via omarchy CLI" grep -q "omarchy \[plugin\] \[disable\] \[$PID\]" "$STUB_LOG"
expect "bindings.lua equals the original" bash -c "[[ \$(sha256sum '$HOME/.config/hypr/bindings.lua' | cut -d' ' -f1) == $B0 ]]"
expect "menu file equals the original" bash -c "[[ \$(sha256sum '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' | cut -d' ' -f1) == $M0 ]]"

# --------------------------------------------------------------------------
if ((ONLINE)); then
  section "online: real install from x.ai into the sandbox (free, no sign-in)"
  new_home online
  unset GROKFETCH_TEST_LOOPBACK GROKFETCH_TEST_CA GROKFETCH_TEST_PRIMARY GROKFETCH_TEST_GCS_DOWNLOAD GROKFETCH_TEST_GCS_META
  start_server good >/dev/null 2>&1; kill "$SERVER_PID" 2>/dev/null; SERVER_PID=""
  expect "real install" CLI install
  expect "real grok runs" bash -c "'$HOME/.grok/bin/grok' --version | grep -Eq '^grok [0-9]+\\.[0-9]+\\.[0-9]+'"
  expect "real install is idempotent" bash -c "'$P/bin/omarchy-grok-build' install 2>&1 | grep -q 'already installed'"
  expect "grok's own updater agrees nothing is pending" bash -c "[[ \$('$HOME/.grok/bin/grok' update --check --json | jq -r '.updateAvailable') == false ]]"
  expect "real status --json" bash -c "[[ \$('$P/bin/omarchy-grok-build' status --json | jq -r '.installed') == true ]]"
fi

printf '\n%d passed, %d failed, %d skipped\n' "$pass" "$fail" "$skip"
export HOME=$REAL_HOME
((fail == 0))
