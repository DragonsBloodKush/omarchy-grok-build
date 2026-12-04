# Changelog

## Unreleased

- Repository moved to https://github.com/dbk-omarchy/omarchy-grok-build. The old DragonsBloodKush URL redirects. Plugin id is unchanged (`dragonsbloodkush.grok-build`), so existing installs keep updating.

## 0.4.3

- **A dispatched task does not stay "running" when output capture outlives grok.** The headless run is its own process group. After grok exits, or when the time limit is up, waiting for stdout and stderr stops within a few seconds. A child that still holds those pipes is signaled with the group, and the task is recorded as done, failed, or timed out.

## 0.4.2

- **A new Grok Build download is checked against a pinned SHA-256 before it is run.** The digest lives in `lib/grok-pins.json`, which ships with this plugin, so it exists before the first install. Bucket metadata and a hash saved from an earlier download are not that check. If the pin is missing or the bytes differ, the file is discarded and never executed. `--force` does not skip it. xAI does not publish a signature or a checksum file for this binary; see README, "Updating the pinned digest", for how a new release is added. The current pin is Grok Build 1.0.100 for Linux x86_64 and aarch64.
- **Background jobs keep a bounded amount of output.** Headless stdout is capped at 4 MiB (a prefix). stderr keeps the last 256 KiB. On failure the message is a short tail read from the end of that file, not the whole file loaded into memory.

## 0.4.1

- Plugin id is now `dragonsbloodkush.grok-build` (was `puna1.grok-build`); author and copyright holder are Brent Norris. Install from the public repo: `omarchy plugin add https://github.com/DragonsBloodKush/omarchy-grok-build --enable`.


## 0.4.0

- **Dispatch opens Grok's agents view.** <kbd>Super</kbd>+<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd>, middle-click and *Grok Build: Dispatch* now open `grok dashboard` in the focused terminal's folder. The cursor starts on + New Agent. The dispatch box is focused only when no agents are open. Grok has no flag to pre-arm the dashboard's worktree toggle or pre-fill the box, so the plugin just opens it. The gum form + headless background run is opt-in: `dispatch_ui=form` (or `--form`, or *Dispatch in the background* in the manager). `dispatch_ui=menu` keeps the one-line prompt; `window` is still accepted as a synonym for `form`.
- **Clearer stop when a headless run needed approval.** A tool that needs approval is refused and the exit code stays 0; the result and notification now say *Stopped: needed approval for the command* with a hint to open the session and approve, or to pick Auto — not *Status: failed (exit 0)*.
- **Auto mode in the opt-in form.** New choices *Auto in a new git worktree* (the form default, `--permission-mode auto --worktree=omarchy-<id> --sandbox workspace`) and *Auto in place*. Verified against Grok 1.0.98: `--permission-mode auto` is a real headless flag and is wired through `default_auto_mode`. Still never `--always-approve`.
- **Omarchy plugin guide** (`default/agents/skills/omarchy-make-plugin`): the bar widget now ships `i18n/en.json` and reads strings through `Commons.Translations`, sanitizes dynamic text before it reaches the tooltip, and uses the brace-escape `"\u{F06A9}"` for the icon glyph past U+FFFF.
- No re-run of `integrate` is needed: the same bindings and menu entries call `dispatch`, which changed behind them. A new manager row, *Dispatch in the background*, is only in the manager script (not a new keybinding).
- Tests: offline checks cover the new default, Auto flags, the approval-stop label, and the form's Auto default.


## 0.3.0

- **Agents view by default.** The open key (`SUPER + SHIFT + K`), the bar click and *Trigger → Grok Build* now open Grok Build's Agent Dashboard (`grok dashboard`), the terminal agents list with a dispatch box, in the focused terminal's folder. `open_view=chat` or `open --chat` gives the plain chat; a grok without the command, a dashboard turned off in Grok's config, or a prompt/arguments for grok fall back to the chat automatically. (The Agents Window desktop app is a separate GUI product with no CLI entry point; it is not installed or launched.)
- **Dispatch is now a window, not a one-line box.** A floating Omarchy terminal runs a `gum` form: multi-line task, project filter (focused terminal's folder first, Home, Other folder), what Grok may change (worktree first), summary and Start/Cancel. Errors stay on screen until a key is pressed. `dispatch_ui=menu` restores the one-line prompt. Still never `--always-approve`.
- Fixed: the terminal pickers (manager, `jobs`, `resume`) now use `gum` as intended; the terminal check no longer reads as "not a terminal" inside command substitutions.
- No re-run of `integrate` is needed: the keybindings and menu entries call `open` and `dispatch`, which changed behind them.
- Tests: 194 offline checks, plus an optional run against a real `gum` (`GUM_BIN=/path/to/gum tests/run.sh`) to check every flag the form passes.


## 0.2.1

- Dispatch defaults to **Edit in a new git worktree** (still never `--always-approve`). If the picked folder is not a git repository, a notification says so and the picker offers in-place editing or read-only, instead of failing silently.
- The dispatch input is self-explanatory: Omarchy's input widget only supports a prompt (used as the placeholder) so that prompt is now *Describe what Grok should do, e.g. fix the failing tests*. The project and permissions pickers use clear *Grok Build: …* headers. In a terminal, gum shows a header, the example placeholder and a hint (*Enter to continue, Esc to cancel. Next you'll pick a project.*).


## 0.2.0

- **Quick dispatch** (`SUPER + ALT + SHIFT + K`, middle-click, *Grok Build: Dispatch*): type a task, pick a recent project, and Grok Build runs it headless in the background (`--prompt-file`, `--output-format json`). Read-only by default; optional worktree or in-place editing with `acceptEdits` and Grok's workspace sandbox. Never `--always-approve`. Desktop notification on completion with *Open session* / *Show result*; time limit; `jobs` list.
- **Project-aware launch**: `SUPER + SHIFT + K` and the bar click open Grok Build in the focused terminal's folder; falls back to `$HOME` or a project picker (`open_fallback`).
- **One-click resume** (`SUPER + CTRL + SHIFT + K`, *Grok Build: Resume*): recent sessions in Omarchy's menu, reopened with `grok --resume` in their folder.
- **Live bar status**: running agents, agents waiting for you (opt-in Grok hook), today's tokens; local files only, no network.
- Keybindings: three actions, default combos you already use are skipped instead of replaced; explicit conflicts refuse the change; a 0.1 binding is upgraded in place keeping your combo.
- Optional config file `~/.config/omarchy-grok-build/config`.
- Test-suite: 159 offline checks (fake headless grok, focused-terminal pty, hook events, token accounting).

## 0.1.0

- Bar widget (then `puna1.grok-build`): status icon with version / update dot, click to launch.
- `omarchy-grok-build` CLI: verified install and update of Grok Build into `~/.grok`, no root.
- Opt-in Omarchy menu entries and a `SUPER + SHIFT + K` keybinding, both reversible byte-for-byte.
- Offline test-suite (89 checks) plus an `--online` real-download check.
