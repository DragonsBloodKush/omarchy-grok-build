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
expect "python compiles" python3 -m py_compile "$ROOT/lib/grokfetch.py" "$ROOT/lib/integrate.py" "$T/fake_server.py" "$T/lua_check.py"
expect "manifest.json is valid JSON" jq -e . "$ROOT/manifest.json"
expect "no symlinks in the repository" bash -c "[[ -z \$(find '$ROOT' -name .git -prune -o -type l -print -quit) ]]"
expect "entry-point exists and CLI is executable" bash -c "test -f '$ROOT/BarWidget.qml' && test -x '$ROOT/bin/omarchy-grok-build'"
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
  grep -q 'shell.json' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
expect "user's own entries and comments survive" bash -c "grep -q 'personal.notes' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' && grep -q 'Extend the Quickshell Omarchy menu' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc'"
expect "user's own binding survives" grep -q 'SUPER + ALT + J' "$HOME/.config/hypr/bindings.lua"
expect "status reports both integrations" bash -c "[[ \$('$P/bin/omarchy-grok-build' status --json --no-check | jq -r '.integration.menu and .integration.keybinding') == true ]]"

HASH1="$(sha256sum "$HOME/.config/hypr/bindings.lua" "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc")"
CLI integrate all --yes >/dev/null 2>&1
expect "integrate is idempotent (files byte-identical on re-run)" bash -c "[[ \"\$(sha256sum '$HOME/.config/hypr/bindings.lua' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc')\" == \"$HASH1\" ]]"
CLI integrate keybinding --yes --keys "SUPER + CTRL + SHIFT + K" >/dev/null 2>&1
expect "re-binding to another combo replaces the block (still one)" bash -c "[[ \$(grep -c '>>> omarchy-grok-build >>>' '$HOME/.config/hypr/bindings.lua') == 1 ]] && grep -q 'SUPER + CTRL + SHIFT + K' '$HOME/.config/hypr/bindings.lua'"
CLI integrate keybinding --yes >/dev/null 2>&1

LUAPY=${LUPA_PYTHON:-python3}
if "$LUAPY" -c 'import lupa' 2>/dev/null; then
  expect "Lua block parses and binds when plugin enabled+present" "$LUAPY" "$T/lua_check.py" "$HOME/.config/hypr/bindings.lua" "$HOME" bound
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
build_fake() { # version dir [tag]
  gcc -DFAKE_VERSION="\"$1\"" -DFAKE_TAG="\"${3:-testbuild}\"" -o "$2/grok-$1-linux-x86_64" "$T/fake_grok.c" && gzip -kf "$2/grok-$1-linux-x86_64" && rm "$2/grok-$1-linux-x86_64"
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
expect "state records the sha256 and verification note" bash -c "jq -e '.sha256[\"9.9.9\"] | length == 64' '$HOME/.local/state/omarchy-grok-build/installed.json'"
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
build_fake 9.9.11 "$WORK/srv" rebuilt                          # server now serves different bytes for 9.9.11
expect_fail "update to a version whose bytes differ from the recorded SHA-256 is refused" FETCH install
expect "refusal left the older working binary in place" bash -c "[[ \$('$HOME/.grok/bin/grok' --version) == *9.9.10* ]]"
build_fake 9.9.11 "$WORK/srv"                                  # restore original bytes

# transport rules
expect_fail "plain http is refused (no fallback to it either)" env GROKFETCH_TEST_PRIMARY="http://127.0.0.1:$PORT/cli" GROKFETCH_TEST_GCS_DOWNLOAD="http://127.0.0.1:$PORT/bucket/cli" python3 "$ROOT/lib/grokfetch.py" latest
expect_fail "unexpected hosts are refused" env GROKFETCH_TEST_PRIMARY="https://example.com/cli" GROKFETCH_TEST_GCS_DOWNLOAD="https://example.org/cli" python3 "$ROOT/lib/grokfetch.py" latest
expect_fail "invalid version string is refused" python3 "$ROOT/lib/grokfetch.py" install --version '1.0.0; rm -rf /'
cp "$WORK/srv/grok-9.9.9-linux-x86_64.gz" "$WORK/srv/grok-8.8.8-linux-x86_64.gz"
python3 - "$WORK/srv/grok-8.8.8-linux-x86_64.gz" <<'PY'
import gzip, sys
open(sys.argv[1], "wb").write(gzip.compress(b"#!/bin/sh\necho not elf\n"))
PY
new_home notelf
net_env
start_server good
expect_fail "a non-ELF payload is refused even with a matching MD5" python3 "$ROOT/lib/grokfetch.py" install --version 8.8.8
expect "no half-installed state after the refusal" bash -c "[[ ! -e '$HOME/.grok/bin/grok' ]]"
build_fake 7.7.7 "$WORK/srv"
mv "$WORK/srv/grok-7.7.7-linux-x86_64.gz" "$WORK/srv/grok-7.7.8-linux-x86_64.gz"
new_home wrongver
net_env
expect_fail "binary reporting a different version than requested is refused" python3 "$ROOT/lib/grokfetch.py" install --version 7.7.8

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

section "uninstall"
new_home un
net_env
start_server good
CLI install >/dev/null 2>&1
CLI integrate all --yes >/dev/null 2>&1
mkdir -p "$HOME/.grok"; echo '{"secret":"x"}' >"$HOME/.grok/auth.json"; echo "keep" >"$HOME/.grok/config-keep"
expect "uninstall --remove-grok --yes" CLI uninstall --remove-grok --yes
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
