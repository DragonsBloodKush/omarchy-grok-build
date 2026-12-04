# Grok Build for Omarchy

A small unofficial helper. [Grok Build](https://x.ai/build) (xAI's `grok` CLI) does the work; this just makes it easier to open and check on from Omarchy.

This is an unofficial community plugin. It is not made or endorsed by xAI. Grok Build and Grok are xAI's.

<img src="preview.png" alt="Grok Build on Omarchy: bar status tooltip and an agent session" width="960">

- **Dispatch in Grok's own UI**: <kbd>Super</kbd>+<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> (or middle-click) opens the same agents view in the folder of the terminal you are looking at. The cursor starts on + New Agent. The dispatch box is focused only when you have no agents; otherwise the list is focused, and typing moves into the box. The optional background form (`dispatch_ui=form`) is still there if you want a headless run.
- **Agents view by default**: <kbd>Super</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> opens Grok Build's own agents dashboard (`grok dashboard`: all your sessions, what each is doing, a dispatch box) in that same folder. Prefer the plain chat? `open_view=chat`.
- **Resume**: <kbd>Super</kbd>+<kbd>Ctrl</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> lists your recent Grok sessions and reopens the one you pick in its project folder.
- **Bar status** (optional, a normal Omarchy bar widget): how many Grok agents are running, how many wait for you, and today's tokens — read from Grok's own files every few seconds, no network. Dim while Grok Build is not installed, accent-coloured while an update is available or an agent waits for you. Click to open, middle-click to dispatch, right-click for the manager.
- **Omarchy menu** entries *Trigger → Grok Build*, *Grok Build: Dispatch*, *Grok Build: Resume* and *Update → Grok Build* (added only when you ask).
- **Keybindings** (added only when you ask; a combination that is already taken is never replaced).
- **Install and update** of Grok Build that needs no root, edits none of your shell files and checks what it downloads (see [Security](#security)).

Works with Omarchy 4 (the Quickshell-based shell; plugin manifest `schemaVersion: 1`), on x86_64 and aarch64 Linux.

## Install

```sh
omarchy plugin add https://github.com/dbk-omarchy/omarchy-grok-build --enable
~/.config/omarchy/plugins/dragonsbloodkush.grok-build/bin/omarchy-grok-build integrate
```

The first command clones this repository into `~/.config/omarchy/plugins/dragonsbloodkush.grok-build` and puts the icon on your bar. The plugin id keeps its original name, `dragonsbloodkush.grok-build`, so existing installs keep updating. It asks you to confirm before it clones. With `--enable` it then asks which bar section to use (right is the default). Omarchy does not run an install hook, so the menu and keybindings stay as they are until the second command.

`integrate` adds the menu entries and the three keybindings. It lists the files it will edit, saves a copy of each, and asks before it writes. A key combination that is already taken is skipped. Add `--yes` to skip that question.

Then install Grok Build, if it is not installed yet:

1. Click the bar icon, or run `~/.config/omarchy/plugins/dragonsbloodkush.grok-build/bin/omarchy-grok-build install`. The program is downloaded, verified, and placed in `~/.grok`. An existing install is left alone (see [Already have Grok Build?](#already-have-grok-build)).
2. Sign in by opening Grok Build (<kbd>Super</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd>, or click the icon). The first launch opens your browser. On a machine without one, use `grok login --device-auth`. For scripts, export `XAI_API_KEY`. The plugin never reads, stores, or sends your credentials. They stay in `~/.grok/auth.json`, managed by `grok`.

Run the same script with no arguments to open the manager. To type `omarchy-grok-build` without the long path, add that `bin` folder to your PATH or alias it. The bar icon and the menu work without it.

### Requirements

| Needed | Why | On Omarchy |
| --- | --- | --- |
| Omarchy 4 with the plugin shell | runs the bar icon | yes |
| `python3` (standard library only) | verified download, config edits | yes |
| `jq` | reads `manifest.json` and status | yes |
| `gum` | the interactive manager (optional) | yes |
| Network access to `x.ai` and `storage.googleapis.com` over HTTPS | download and version check | needs a connection |

No other packages are installed. No sudo or pkexec is required, and none is ever used.

## Update

```sh
omarchy plugin update
```

This updates every git plugin you have installed. It shows a diff for each one, then asks you to confirm. If that diff opens in a pager, press `q` to leave it, then confirm. To update only this plugin:

```sh
omarchy plugin update dragonsbloodkush.grok-build
```

The menu entries and keybindings already call the script in the plugin folder, and the update replaces that script in place, so `integrate` can stay as it is. When a release adds menu entries or keybindings, run `integrate` again. It keeps the key combinations you already picked.

## Remove

```sh
~/.config/omarchy/plugins/dragonsbloodkush.grok-build/bin/omarchy-grok-build unintegrate
omarchy plugin remove dragonsbloodkush.grok-build
```

Run `unintegrate` first, while the script is still installed. It deletes the menu entries, the keybindings, and the waiting-count hook. `omarchy plugin remove` asks, then deletes the plugin. Your Grok sign-in, settings, and sessions in `~/.grok` stay. To hide the icon, or to remove the Grok Build program as well, see [Disable, uninstall](#disable-uninstall).

## Migrating from the old install

If you still have the earlier plugin `puna1.grok-build`, this removes it and installs this repository:

```sh
~/.config/omarchy/plugins/puna1.grok-build/bin/omarchy-grok-build unintegrate && omarchy plugin remove puna1.grok-build --yes && omarchy plugin add https://github.com/dbk-omarchy/omarchy-grok-build --enable --yes && ~/.config/omarchy/plugins/dragonsbloodkush.grok-build/bin/omarchy-grok-build integrate --yes
```

The waiting-count hook is removed with the old plugin and is not added again. To turn it back on: `~/.config/omarchy/plugins/dragonsbloodkush.grok-build/bin/omarchy-grok-build integrate hooks`.

## Use

| You do | What happens |
| --- | --- |
| <kbd>Super</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> / click the bar icon / *Trigger → Grok Build* | Grok Build's **agents view** (`grok dashboard`, see below) opens in your default terminal (via `omarchy-launch-tui`, window class `org.omarchy.grok`) **in the folder of the shell in the focused terminal** (the newest shell child of that window). Omarchy's own helper for a new terminal also reads kitty's focused tab and a Files window; this plugin does not. No such terminal: `$HOME`, or a project picker if you set `open_fallback=picker`. If Grok Build is not installed yet, the installer opens first. `open --chat` (or `open_view=chat`) opens the plain chat instead. |
| <kbd>Super</kbd>+<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> / middle-click / *Grok Build: Dispatch* | The same agents view in the focused terminal's folder. The cursor starts on + New Agent. The dispatch box is focused only when you have no agents; otherwise the list is focused and typing moves into the box. `dispatch_ui=form` (or *Dispatch in the background* in the manager) runs the optional headless form instead. |
| <kbd>Super</kbd>+<kbd>Ctrl</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> / *Grok Build: Resume* | Omarchy's menu lists your 20 most recent Grok sessions (title, project, how long ago); the pick reopens with `grok --resume <id>` in that session's folder. |
| Right-click the icon | The manager: install / update, sign in, dispatch, resume, dispatched tasks, add or remove keybindings, menu entries and the waiting-count hook, check setup. |
| *Update → Grok Build* | Installs or updates the stable release in a floating terminal when this plugin manages Grok Build. A copy from a package is left to `omarchy update`. |

Command line (`omarchy-grok-build <command>`):

```
open [--agents|--chat] [--dir D|--home|--pick] [-- grok args]
                     open the agents view (or --chat) in the focused terminal's folder
                     (or D / $HOME / a picker)
dispatch [--form] [--task T] [--dir D] [--mode read|worktree|auto|auto-edit|edit]
                     open the agents view. Cursor starts on + New Agent; the
                     dispatch box is focused only when no agents are open.
                     `--form` or dispatch_ui=form: the gum window + a headless run
resume [SESSION-ID]  reopen a session in its folder (picker without an id)
jobs [--list]        recent dispatched tasks (pick one to open it)
agents [--json]      running / waiting agents and today's tokens
install | update     install or update (idempotent; --force reinstalls)
status [--json]      installed / latest version, source, integration state
login                sign in
integrate [menu|keybinding|hooks|all] [--keys K] [--dispatch-keys K] [--resume-keys K] [--yes]
unintegrate [menu|keybinding|hooks|all]
uninstall [--remove-grok] [--yes]
doctor               check dependencies and connectivity
```

### Keybindings

| Keys | Action | `integrate` option |
| --- | --- | --- |
| <kbd>Super</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> | open Grok Build here | `--keys` |
| <kbd>Super</kbd>+<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> | dispatch a task | `--dispatch-keys` |
| <kbd>Super</kbd>+<kbd>Ctrl</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> | resume a session | `--resume-keys` |

All three are free in Omarchy's defaults (Omarchy uses `SUPER+K`, `SUPER+ALT+K` and `SUPER+CTRL+K`). Before writing, the plugin reads Omarchy's default bindings and every `~/.config/hypr/*.lua` of yours: a default combination you already use is **skipped** (and reported), never replaced; a combination you ask for explicitly that is taken refuses the whole change. Pass `none` to leave one unbound, e.g. `integrate keybinding --resume-keys none`. Re-running `integrate` keeps the combinations you picked earlier.

## Agents view and the "Agents Window"

Grok Build has two things that sound alike:

- The **Agents Window** is xAI's *desktop app* (an editor-style GUI, installed from a `.deb`/`.rpm`/AppImage; a separate download, signed in with the same account). It has no command-line switch in `grok` and is not something this plugin installs or starts: installing it needs root (a package repository), which this plugin never asks for.
- The **Agent Dashboard** is built into `grok` itself: `grok dashboard` opens a terminal view of all your sessions (Needs input / Working / Idle, grouped by state or folder), with a *+ New Agent* button, a dispatch box, *Open Previous*, a worktree toggle and a peek panel to answer an agent without opening it. This is the "agents view" this plugin opens by default. It runs on Linux and needs nothing beyond your normal Grok sign-in. For plans and limits, see xAI's own [Grok Build docs](https://docs.grok.com/build/overview).

The dashboard takes no arguments, so a prompt or `--continue` passed to `open` uses the chat view. There is no flag to pre-fill the dispatch box or to turn the worktree toggle on. On open, the cursor starts on + New Agent. The dispatch box is focused only when you have no agents; when you do, the list is focused and typing moves into the box. The worktree toggle starts *off* each time (Grok does not store it; turn it on in the dashboard when you want it, or use the optional background form below, which defaults to Auto in a new worktree). The dashboard is skipped (plain chat) when your `grok` has no `dashboard` command or when you switched it off in Grok (`[dashboard] enabled = false` in `~/.grok/config.toml`, or `GROK_AGENT_DASHBOARD=0`).

## Quick dispatch

Press <kbd>Super</kbd>+<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> (or middle-click the bar icon, or *Grok Build: Dispatch*). That opens Grok's **agents view** in the folder of the terminal you are looking at, the same UI as the open key, so you stay in Grok. The cursor starts on + New Agent. Type to use the dispatch box (it is already focused when you have no agents), turn on the worktree toggle if you want it, and start the agent.

The gum form and a headless background run are opt-in: set `dispatch_ui=form`, run `omarchy-grok-build dispatch --form`, or pick *Dispatch in the background* in the manager. `dispatch_ui=menu` keeps Omarchy's one-line prompt. `dispatch_ui=window` is accepted as a synonym for `form` (the 0.3.0 name). Anything given on the command line (`--task`, `--dir`, `--mode`) is not asked again; with all three it starts a headless run straight away.

The form is a small floating Omarchy terminal, made with `gum`, so it takes your theme's colours:

1. **What should Grok do?** A multi-line text area with an example. The keys for new line and submit are shown under it (they differ between `gum` versions).
2. **Which project?** A filter list: the folder of the terminal you came from first, then git repositories you used Grok in recently, then repositories under `~/Code`, `~/Projects`, `~/src`, `~/Work` and similar (two levels deep; set `project_dirs` to change the list). *Home folder* and *Other folder…* (type a path) are always there.
3. **What may Grok change?** **Auto in a new git worktree** is listed first and is the default (change it with `dispatch_mode`; skip the question with `dispatch_ask_mode=no`). If the folder is not a git repository the form says so and offers Auto in place, in-place editing or read-only instead; it never fails silently. The plugin **never** passes `--always-approve`.
4. A summary (task, project, access) and **Start / Cancel**. Ctrl+C cancels at any step; nothing runs until you press Start.

| Choice | Grok flags | What it can do |
| --- | --- | --- |
| **Auto in a new git worktree** (form default) | `--permission-mode auto --worktree=omarchy-<id> --sandbox workspace` | Grok's Auto mode (a safety-check classifier; on unless you turned `[auto_mode] enabled` off in Grok) decides what may run, in a fresh worktree under `~/.grok/worktrees/`, so your checkout is untouched. A call the check will not allow fails, and Grok tells the model, because a headless run cannot ask you. |
| **Edit in a new git worktree** | `--permission-mode acceptEdits --worktree=omarchy-<id> --sandbox workspace` | Edits files in a fresh worktree. Other commands are refused. |
| **Auto in place** | `--permission-mode auto --sandbox workspace` | Auto, but edits stay in the project. |
| **Read-only** | `--permission-mode default` | Reads files and runs Grok's built-in read-only commands, then reports. Every edit or other command is refused. |
| **Edit files in place** | `--permission-mode acceptEdits --sandbox workspace` | Edits files in the project itself. Other commands are refused. |

Grok runs as `grok -p` would (headless, `--prompt-file`, `--output-format json`, `--no-auto-update`) under its own session id, detached from the terminal, in its own process group, with a time limit (`dispatch_timeout_minutes`, 60 by default; then the group is stopped like Ctrl+C and the task is recorded as timed out). If grok exits while a process it started still holds the output pipe, the wait for that output is a few seconds, the group is stopped, and the task is recorded as finished or failed. The plugin **never** passes `--always-approve`. A tool call that still needs approval is refused, the exit code stays 0, and the result is labelled *Stopped: needed approval for the command*, not *failed (exit 0)*, with a hint to open the session and approve, or to pick Auto. The workspace sandbox (Landlock + bubblewrap) keeps edits inside the project. If a built-in sandbox cannot be applied, Grok warns and continues without it, unless that profile cannot be applied safely, in which case Grok refuses to start and the failure notification shows why. Set `dispatch_sandbox=off` to run without the sandbox. Headless runs do not load project permission rules, instructions, or skills from `.grok/` unless that folder was already trusted. This plugin never passes `--trust`.

When it finishes you get a notification with the first lines of the answer. **Click it** (or *Open session*) to reopen the session interactively in Grok Build, in the worktree if one was made; *Show result* opens the full answer in a pager. Failures are critical notifications with Grok's error. `omarchy-grok-build jobs` lists recent tasks; everything lives in `~/.local/state/omarchy-grok-build/jobs/<id>/` (private to you).

## Bar status

`3 · !1 · 45k` reads: three Grok agents running (Grok Build windows plus dispatched tasks), one waiting for you, 45k tokens used today. The tooltip spells it out. Sources, all local:

- **Running**: `~/.grok/active_sessions.json` (Grok's own list of open sessions; only entries whose process is alive and is `grok` are counted) plus dispatched tasks whose runner is alive.
- **Tokens today**: the per-turn counts in `~/.grok/sessions/*/*/usage.json` for turns that ended today. Each turn adds uncached input, cached input, output, and cache writes. Grok's input count already includes cached reads, so those are not added a second time. This is the same split Omarchy's `omarchy-agent-usage-grok` uses. A forked session's copied turns are not counted twice. Only files changed today are opened, and results are cached.
- **Waiting**: Grok keeps "waiting for approval / a question" in memory only, so this needs the opt-in **waiting-count hook**: manager → *Add waiting-count hook*, or `omarchy-grok-build integrate hooks`. It adds one file, `~/.grok/hooks/omarchy-grok-build.json`, which records "waiting" when Grok shows a permission prompt or asks a question and clears it when you answer. The hook only writes a small marker file, does not deny or change what Grok does, and does nothing once the plugin is removed. Grok runs hooks in `~/.grok/hooks` without a folder-trust prompt. Hooks that live inside a project are skipped until you trust that project. Without the hook the bar shows running and tokens only.

Polling is every 10 seconds (`agentPollSeconds`, 3–120) and runs one small Python process; it never uses the network.

### Bar settings

In the widget's settings (or `shell.json`): *Show running and waiting agents* (on), *Show today's tokens* (on), *Agent refresh (seconds)* (10), *Show version next to the icon* (off by default), *Check for updates* (on) and *Update check interval (hours)* (6). The update check fetches one small text file, `https://x.ai/cli/stable`, and sends nothing about you. Turn it off and the plugin never touches the network on its own.

Move or hide the icon with `omarchy bar` (for example `omarchy bar move dragonsbloodkush.grok-build --section left`), or turn it off entirely with `omarchy plugin disable dragonsbloodkush.grok-build`.

### Config file

Optional, `~/.config/omarchy-grok-build/config`, one `key=value` per line (read as data, never executed):

```
open_view=agents            # agents | chat   (what the open key / bar click shows)
open_fallback=home          # home | picker | work   (no terminal focused)
project_dirs=~/Code:~/Work  # where the project picker looks for git repos
dispatch_mode=auto          # auto | worktree | auto-edit | read | edit (form default)
dispatch_ask_mode=yes       # no = always use dispatch_mode
dispatch_ui=dashboard       # dashboard | form | menu   (window is an alias for form)
dispatch_sandbox=auto       # auto | off | read-only | strict
dispatch_timeout_minutes=60
dispatch_model=             # a Grok model id; empty = your default
dispatch_max_turns=         # empty = Grok's default
```

### Already have Grok Build?

The plugin uses what you have:

- Installed from a package (Omarchy's *Install → AI → CLI → Grok Build*, or an AUR package): the plugin launches it and shows its version, but leaves updating to your package manager (`omarchy update`).
- Installed some other way outside `~/.grok`: left alone as well.
- Installed in `~/.grok` (by this plugin or by xAI's own installer): the plugin updates it in place, using the same file layout, so `grok update` keeps working too.

## Security

Grok Build runs as you and can edit files and run commands, so how it gets onto your machine matters.

What the plugin does when it installs or updates:

1. Every request is **HTTPS**; a redirect to a plain-HTTP URL or to an unexpected host is refused. Only `x.ai` and `storage.googleapis.com` are contacted.
2. The release number comes from `https://x.ai/cli/stable` (xAI's documented channel pointer), with the public bucket as a fallback.
3. The artifact is downloaded from `https://x.ai/cli/` and its **size and MD5 are compared with the object metadata** the public bucket `grok-build-public-artifacts` reports. That catches a truncated or swapped CDN copy. It is not a first-install integrity check: the metadata comes from the same artifact store as the file. If the CDN copy fails, the bucket copy has to pass the same size and MD5 check.
4. **Before the file is made executable or run**, its SHA-256 must match the digest pinned in [`lib/grok-pins.json`](lib/grok-pins.json). That file is part of this repository, so the digest is already there on a first install. No pin, or a different digest: the download is deleted and never executed. A hash saved from a previous download does not stand in for the pin. `--force` does not skip it.
5. The unpacked file must be a 64-bit **ELF executable for this CPU**, within a size cap. Only then is it run, and it must report exactly the requested version before it replaces anything. A failed install leaves your working copy untouched.
6. The SHA-256 of every installed release is recorded (`~/.local/state/omarchy-grok-build/installed.json`). If the same version number later arrives with different bytes, the update is refused unless you pass `--force`. `--force` still cannot override step 4.
7. Everything is user-level. Nothing runs as root. Nothing is piped into a shell. Your `.bashrc`, `.zshrc` and other shell files are not edited (Omarchy already has `~/.local/bin` on `PATH`, where the plugin links `grok` if nothing is there yet).

xAI does not publish a signature or a checksum file for the `grok` binary. The upstream install script downloads it and runs it. The bucket objects have no checksum sidecar. Step 4 is the check this plugin can do on a first install: compare the bytes to a digest that was reviewed into this repo, instead of trusting the download to name its own hash.

The pin covers specific releases (currently 1.0.100 for Linux x86_64 and aarch64). A newer stable build is not installed until this plugin is updated with its digest. The bar can still say an update exists. If you want Arch's signed-package chain instead, install Grok Build from Omarchy's package (*Install → AI → CLI → Grok Build*); the plugin will then just launch and monitor it.

### Updating the pinned digest

`lib/grok-pins.json` maps `version → architecture → sha256`. To add a Grok Build release:

1. Read the version from `https://x.ai/cli/stable`.
2. Download `grok-<version>-linux-x86_64.gz` and `grok-<version>-linux-aarch64.gz` from `https://x.ai/cli/` (the same objects are in the public bucket `grok-build-public-artifacts`).
3. Decompress each archive and hash the bytes with `sha256sum`. Do not run the file. Running it is not how the digest is learned.
4. Optional cross-check, still without running it. The npm packages `@xai-official/grok-linux-x64` and `@xai-official/grok-linux-arm64` at that version contain `package/bin/grok.br`. Verify the tarball against the registry `dist.integrity` (sha512), decompress the brotli payload, and confirm the SHA-256 matches the file from step 3. npm signs that tarball integrity when the package is published. That is not a key held by this plugin and not a signature of the ELF, so the digest committed here remains the check a first install uses.
5. Add the version under `versions`. Leave older versions in the file so installing one of those still verifies. Ship a plugin release.

1.0.100 was pinned this way. The gzip MD5 matched the bucket metadata, the decompressed sizes matched the raw objects, both files are ELF for the named architecture, and both SHA-256 values matched the integrity-checked npm payloads.

The plugin does not store or transmit secrets, keys or tokens, never opens `~/.grok/auth.json` (it only checks whether the file exists, to show "not signed in yet"), and has no telemetry.

### Config edits (opt-in, reversible)

The menu, keybinding and hook edits are made **only when you ask**. Menu and keybindings go between marker lines:

```
// >>> omarchy-grok-build >>>   ...   // <<< omarchy-grok-build <<<      (menu, JSONC)
-- >>> omarchy-grok-build >>>   ...   -- <<< omarchy-grok-build <<<      (Hyprland Lua)
```

in `~/.config/omarchy/extensions/omarchy-menu.jsonc` and `~/.config/hypr/bindings.lua`. A copy of each file is saved to `~/.local/state/omarchy-grok-build/backups/` first, symlinked (dotfile-managed) files are edited through the link, and removal restores the files byte for byte. Both edits are also self-disabling: the menu rows only show, and the bindings only register, while the plugin is installed **and** enabled. The waiting-count hook is a separate file the plugin owns (`~/.grok/hooks/omarchy-grok-build.json`); it is never written over a file it did not create, and removing it deletes just that file.

## Disable, uninstall

| Goal | Command |
| --- | --- |
| Hide the bar icon (keeps everything else) | `omarchy plugin disable dragonsbloodkush.grok-build` |
| Turn it back on | `omarchy plugin enable dragonsbloodkush.grok-build` |
| Remove the menu entries, keybindings and hook | `omarchy-grok-build unintegrate` |
| Remove the plugin's edits **and** hide the icon | `omarchy-grok-build uninstall` |
| …and also remove the Grok Build program this plugin installed | `omarchy-grok-build uninstall --remove-grok` |
| Delete the plugin | `unintegrate`, then `omarchy plugin remove dragonsbloodkush.grok-build` |

Your Grok sign-in, settings and sessions in `~/.grok` are **never** deleted by the plugin. Remove that folder yourself if you want them gone. Disabling the plugin hides the menu rows at once and drops the keybinding at the next Hyprland reload; `unintegrate` deletes the text outright.

To delete the plugin, run `unintegrate` first, then `omarchy plugin remove dragonsbloodkush.grok-build` (see [Remove](#remove)). To also remove the Grok Build program this plugin installed, run `omarchy-grok-build uninstall --remove-grok` before `omarchy plugin remove`. That command removes the menu, keybindings, and hook, and hides the icon.

## How it works

Omarchy plugins are QML widgets that run inside `omarchy-shell`; `omarchy plugin add` clones the repository and runs no scripts. So this plugin is a thin bar widget (`BarWidget.qml`) plus one script:

```
manifest.json         plugin manifest (schemaVersion 1, bar-widget)
BarWidget.qml         bar icon: status, click handling
bin/omarchy-grok-build   CLI and interactive manager (bash)
lib/grokfetch.py      verified install / update / check (Python standard library)
lib/grok-pins.json    SHA-256 pins for grok binaries this plugin is willing to run
lib/integrate.py      reversible menu, keybinding and hook edits
lib/agents.py         reads Grok's local files: running/waiting agents, tokens, sessions, projects
lib/jobs.py           quick dispatch: runs headless grok in the background, notifies
tests/                offline test-suite (see below)
```

Official sources used: the install location and release channels of Grok Build from [x.ai/cli](https://x.ai/cli) and the [Grok Build docs](https://docs.grok.com/build/overview); the source of the CLI is [xai-org/grok-build](https://github.com/xai-org/grok-build).

## Development

```sh
tests/run.sh             # offline: loopback HTTPS server, compiled stand-in `grok`, simulated $HOME
tests/run.sh --online    # also installs the real Grok Build from x.ai into a throw-away $HOME
omarchy plugin validate .
```

`tests/run.sh` never touches your real home directory. Set `OMARCHY_SRC` (an Omarchy checkout) and `MARKETPLACE_SRC` (a checkout of `omacom/omarchy-plugin-marketplace`) to also run Omarchy's own manifest validator and the marketplace's compatibility and security-baseline checks.

## License

MIT. Grok Build itself is a separate product of SpaceXAI under its own terms.
